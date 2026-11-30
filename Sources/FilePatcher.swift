import Foundation

/// 工程自有文件的**局部补丁**。
///
/// 为什么不整份覆盖：这些是项目自己的代码（例如 Assets/Editor/Perforce/CmdUtils.cs），
/// 整份覆盖会在别人改进它之后把改动冲掉。这里只按「锚点 → 替换」改几段，
/// 锚点找不到就报冲突、绝不硬写，可重复执行（已经是目标内容就跳过）。
///
/// 规则存在 App 包里的 Resources/patches/*.json，由 build.sh 拷进去。
struct FilePatchRule: Decodable, Equatable {
    let find: String
    let replace: String
}

struct FilePatch: Decodable, Identifiable, Equatable {
    let id: String
    let relativePath: String
    let rules: [FilePatchRule]

    /// 兜底文案：规则没写说明时用文件名
    var basename: String { (relativePath as NSString).lastPathComponent }
}

enum FilePatchStatus: Equatable {
    case applied          // 全部规则已是目标内容
    case pending          // 全部规则都还能匹配到锚点 → 需要打
    case partial          // 一部分已打、一部分还能打
    case conflict(String) // 锚点找不到（工程已改动）或文件不存在

    var isPending: Bool {
        switch self {
        case .pending, .partial: return true
        case .applied, .conflict: return false
        }
    }
}

enum FilePatcher {
    static let folderName = "patches"

    /// 从 App 包里读全部补丁定义。读不到返回空（不影响其它功能）。
    static func loadAll() -> [FilePatch] {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent(folderName) else { return [] }
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var patches: [FilePatch] = []
        for url in files where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url) else { continue }
            if let list = try? JSONDecoder().decode([FilePatch].self, from: data) {
                patches.append(contentsOf: list)
            }
        }
        return patches
    }

    static func status(of patch: FilePatch, projectPath: String) -> FilePatchStatus {
        guard !projectPath.isEmpty else { return .conflict("未设置工程路径") }
        let url = URL(fileURLWithPath: projectPath).appendingPathComponent(patch.relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return .conflict("文件不存在或无法读取")
        }

        var applied = 0
        var pending = 0
        for rule in patch.rules {
            if text.contains(rule.replace) { applied += 1 }
            else if text.contains(rule.find) { pending += 1 }
            else { return .conflict("锚点未找到（这段代码已被改动）") }
        }
        if pending == 0 { return .applied }
        if applied == 0 { return .pending }
        return .partial
    }

    /// 打补丁。已跟踪的文件先 `p4 edit`，保证一次干净同步后补丁仍在 CL 里。
    static func apply(_ patch: FilePatch, projectPath: String, p4: P4Manager, changelist: String) -> InjectorResult {
        let url = URL(fileURLWithPath: projectPath).appendingPathComponent(patch.relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return InjectorResult(basename: patch.basename, action: "补丁跳过：文件不存在", ok: false)
        }
        guard var text = try? String(contentsOf: url, encoding: .utf8) else {
            return InjectorResult(basename: patch.basename, action: "补丁跳过：无法读取（编码问题）", ok: false)
        }

        var changed = 0
        var refreshed = 0
        for rule in patch.rules {
            if text.contains(rule.replace) { refreshed += 1; continue }
            guard text.contains(rule.find) else {
                return InjectorResult(basename: patch.basename,
                                      action: "补丁冲突：锚点未找到，已跳过（工程代码可能被改过）", ok: false)
            }
            text = text.replacingOccurrences(of: rule.find, with: rule.replace)
            changed += 1
        }

        if changed == 0 {
            return InjectorResult(basename: patch.basename,
                                  action: "补丁已在位（\(refreshed) 段规则均已生效）", ok: true)
        }

        // 已跟踪 → 先 checkout，再写
        if p4.isTracked(file: url.path) {
            let r = p4.edit(file: url.path, changelist: changelist)
            if !r.ok && !UnityInjector.isAlreadyOpened(r) {
                let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                return InjectorResult(basename: patch.basename, action: "补丁失败：p4 edit 未成功（\(msg.prefix(80))）", ok: false)
            }
        }

        do {
            try UnityInjector.writeFile(Data(text.utf8), to: url)
        } catch {
            return InjectorResult(basename: patch.basename, action: "补丁写入失败：\(error.localizedDescription)", ok: false)
        }

        // 写完自检：每段替换的目标内容都得在
        let after = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let missing = patch.rules.filter { !after.contains($0.replace) }.count
        if missing > 0 {
            return InjectorResult(basename: patch.basename, action: "补丁写入后仍有 \(missing) 段未生效", ok: false)
        }
        return InjectorResult(basename: patch.basename, action: "已打补丁（\(changed) 段，已放入 CL \(changelist.isEmpty ? "default" : changelist)）", ok: true)
    }
}
