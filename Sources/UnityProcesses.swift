import Foundation

/// Unity 进程快照（给主界面状态卡用）。
/// 用 pgrep -fl 读，不依赖 ps（某些受限环境里 /bin/ps 会被拒）。
struct UnityProcess: Identifiable, Hashable {
    enum Kind: String { case editor, importWorker, hub }
    let pid: Int
    let kind: Kind
    let projectPath: String?

    var id: Int { pid }

    var projectName: String? {
        guard let p = projectPath, !p.isEmpty else { return nil }
        let parts = p.split(separator: "/").map(String.init)
        // .../client/unity → "client/unity"，大多数工程最后一级都叫 unity，单看一级没信息量
        return parts.suffix(2).joined(separator: "/")
    }
}

struct UnityProcessSnapshot: Equatable {
    var editors: [UnityProcess] = []
    var workers: [UnityProcess] = []
    var hubs: [UnityProcess] = []

    var editorRunning: Bool { !editors.isEmpty }
    var hubRunning: Bool { !hubs.isEmpty }
}

enum UnityProcessScanner {
    static func scan() -> UnityProcessSnapshot {
        var snap = UnityProcessSnapshot()

        for line in pgrep("Unity.app/Contents/MacOS/Unity") {
            guard let (pid, cmd) = split(line) else { continue }
            if cmd.contains("AssetImportWorker") {
                snap.workers.append(UnityProcess(pid: pid, kind: .importWorker, projectPath: arg(cmd, "-projectPath")))
            } else if cmd.contains("UnityShaderCompiler") || cmd.contains("Unity.Licensing") {
                continue
            } else {
                snap.editors.append(UnityProcess(pid: pid, kind: .editor,
                                                 projectPath: arg(cmd, "-projectpath") ?? arg(cmd, "-projectPath")))
            }
        }

        for line in pgrep("Unity Hub.app/Contents/MacOS/Unity Hub") {
            guard let (pid, cmd) = split(line) else { continue }
            // Electron 的 helper 进程不算
            if cmd.contains("--type=") { continue }
            snap.hubs.append(UnityProcess(pid: pid, kind: .hub, projectPath: nil))
        }
        return snap
    }

    private static func pgrep(_ pattern: String) -> [String] {
        let r = Shell.run("/usr/bin/pgrep", args: ["-fl", pattern])
        guard r.ok else { return [] }
        return r.stdout.split(separator: "\n").map(String.init)
    }

    private static func split(_ line: String) -> (Int, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " "),
              let pid = Int(trimmed[..<space]) else { return nil }
        return (pid, String(trimmed[trimmed.index(after: space)...]))
    }

    /// 取 `-flag value`；value 可能含空格（路径），取到下一个 " -" 为止
    private static func arg(_ cmd: String, _ flag: String) -> String? {
        guard let r = cmd.range(of: flag + " ") else { return nil }
        let rest = cmd[r.upperBound...]
        if let next = rest.range(of: " -") {
            return String(rest[..<next.lowerBound])
        }
        return String(rest)
    }
}
