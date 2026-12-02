import Foundation

enum Watchdog {
    static func renderedScript(unityProjectPath: String, unityEditorBinary: String) throws -> String {
        guard let url = Bundle.main.url(forResource: "watchdog.sh", withExtension: "tmpl") else {
            throw NSError(domain: "Watchdog", code: 1, userInfo: [NSLocalizedDescriptionKey: "watchdog.sh.tmpl not found in bundle Resources"])
        }
        let tmpl = try String(contentsOf: url, encoding: .utf8)
        return tmpl
            .replacingOccurrences(of: "@@PROJECT_PATH@@", with: unityProjectPath)
            .replacingOccurrences(of: "@@UNITY_BIN@@", with: unityEditorBinary)
            .replacingOccurrences(of: "@@BASE_DIR@@", with: AppPaths.watchdogBaseDir.path)
            .replacingOccurrences(of: "@@PINFO_BIN@@",
                                  with: Bundle.main.url(forResource: "xyy-pinfo", withExtension: nil)?.path ?? "")
    }

    static func isInstalledScriptOutdated(unityProjectPath: String, unityEditorBinary: String) -> Bool {
        guard let installed = try? String(contentsOf: AppPaths.watchdogScript, encoding: .utf8),
              let expected = try? renderedScript(unityProjectPath: unityProjectPath, unityEditorBinary: unityEditorBinary) else {
            return true
        }
        return installed != expected
    }

    static func renderScript(unityProjectPath: String, unityEditorBinary: String) throws {
        let script = try renderedScript(unityProjectPath: unityProjectPath, unityEditorBinary: unityEditorBinary)
        try FileManager.default.createDirectory(at: AppPaths.watchdogBaseDir, withIntermediateDirectories: true)
        try script.write(to: AppPaths.watchdogScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: AppPaths.watchdogScript.path
        )
    }

    static func start() -> ShellResult {
        Shell.bash(AppPaths.watchdogScript.path, args: ["start"])
    }

    static func stop() -> ShellResult {
        Shell.bash(AppPaths.watchdogScript.path, args: ["stop"])
    }

    /// watchdog 的活跃状态以 **pid 文件**为准，不依赖 shell 的 stdout。
    /// 从 LaunchServices（双击 / open）启动时，子进程 stdout 有时拿不到，
    /// 之前就会把"没输出"误显示成状态未知。pid 文件 + kill(0) 是权威的。
    static let pidFile = AppPaths.watchdogBaseDir.appendingPathComponent("watchdog.pid")

    static func status() -> WatchdogStatus {
        let filePID = readPIDFile()
        if let filePID, processIsAlive(filePID) {
            return WatchdogStatus(running: true, pid: filePID, raw: "watchdog running: pid=\(filePID)")
        }

        // 脚本没装过时给明确提示（而不是空白）
        guard FileManager.default.fileExists(atPath: AppPaths.watchdogScript.path) else {
            return WatchdogStatus(running: false, pid: nil, raw: "(script not initialized)")
        }

        // 再问一次脚本（兼容 pid 文件被清掉但进程还活着的情况），拿不到就当未运行
        let r = Shell.bash(AppPaths.watchdogScript.path, args: ["status"])
        let raw = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.contains("watchdog running"), let range = raw.range(of: "pid=") {
            let digits = raw[range.upperBound...].prefix { $0.isNumber }
            if let pid = Int(digits) {
                return WatchdogStatus(running: true, pid: pid, raw: raw)
            }
        }
        return WatchdogStatus(running: false, pid: nil, raw: raw.isEmpty ? "watchdog not running" : raw)
    }

    private static func readPIDFile() -> Int? {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func processIsAlive(_ pid: Int) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    static func tailLog(lines: Int = 50) -> String {
        guard FileManager.default.fileExists(atPath: AppPaths.watchdogLog.path) else { return "" }
        let r = Shell.run("/usr/bin/tail", args: ["-n", String(lines), AppPaths.watchdogLog.path])
        return r.stdout
    }

    private static let killEventFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        return f
    }()

    static func parseLastKillEvent(from logTail: String) -> KillEvent? {
        // log lines look like: [2026-05-07 20:34:48] freeze detected: <reason>
        for raw in logTail.split(separator: "\n").reversed() {
            let line = String(raw)
            guard line.hasPrefix("["), let rb = line.firstIndex(of: "]") else { continue }
            let dateStr = String(line[line.index(after: line.startIndex)..<rb])
            guard let date = killEventFormatter.date(from: dateStr) else { continue }
            let rest = line[line.index(after: rb)...]
            guard let r = rest.range(of: "freeze detected:") else { continue }
            let reason = rest[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            return KillEvent(date: date, reason: reason)
        }
        return nil
    }

    static func currentRunningConfig() -> WatchdogConfig? {
        guard let text = try? String(contentsOf: AppPaths.watchdogScript, encoding: .utf8) else { return nil }
        guard let project = extractShellValue(text, key: "PROJECT_PATH"),
              let editor = extractShellValue(text, key: "UNITY_BIN") else { return nil }
        return WatchdogConfig(project: project, editor: editor)
    }

    private static func extractShellValue(_ text: String, key: String) -> String? {
        let pattern = "^\(NSRegularExpression.escapedPattern(for: key))=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let valRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[valRange])
    }
}
