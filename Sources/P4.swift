import Foundation

struct P4Manager {
    let p4Binary: String
    let p4Port: String
    let p4Client: String
    let p4User: String
    let p4Password: String
    let cwd: String?

    private var p4Env: [String: String] {
        var e = ProcessInfo.processInfo.environment
        // GUI apps may have a truncated environment; backfill critical keys so p4 finds ~/.p4tickets etc.
        if e["HOME"] == nil || e["HOME"]!.isEmpty { e["HOME"] = NSHomeDirectory() }
        if e["PATH"] == nil || e["PATH"]!.isEmpty { e["PATH"] = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" }
        if e["USER"] == nil || e["USER"]!.isEmpty { e["USER"] = NSUserName() }
        if e["LOGNAME"] == nil || e["LOGNAME"]!.isEmpty { e["LOGNAME"] = NSUserName() }
        if !p4Port.isEmpty { e["P4PORT"] = p4Port }
        if !p4Client.isEmpty { e["P4CLIENT"] = p4Client }
        // auto-detect P4USER from ~/.p4tickets if not manually set
        let user = p4User.isEmpty ? Self.userFromTickets(for: p4Port) : p4User
        if !user.isEmpty { e["P4USER"] = user }
        if !p4Password.isEmpty { e["P4PASSWD"] = p4Password }
        return e
    }

    private static func userFromTickets(for p4Port: String) -> String {
        guard !p4Port.isEmpty else { return "" }
        let ticketsPath = NSHomeDirectory() + "/.p4tickets"
        guard let content = try? String(contentsOfFile: ticketsPath, encoding: .utf8) else { return "" }
        let normalizedPort = p4Port.hasPrefix("ssl:") ? String(p4Port.dropFirst(4)) : p4Port
        for line in content.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let server = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let userTicket = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let userParts = userTicket.split(separator: ":", maxSplits: 1)
            guard userParts.count == 2 else { continue }
            let user = String(userParts[0])
            if server == normalizedPort || server == p4Port {
                return user
            }
        }
        return ""
    }

    func readEnv() -> (P4Env, String?) {
        var env = P4Env()
        let infoR = Shell.run(p4Binary, args: ["info"], cwd: cwd, env: p4Env)
        guard infoR.ok else {
            return (env, "p4 info: \(infoR.stderr.isEmpty ? infoR.stdout : infoR.stderr)")
        }
        let setR = Shell.run(p4Binary, args: ["set"], cwd: cwd, env: p4Env)
        for raw in setR.stdout.split(separator: "\n") {
            let s = String(raw)
            if s.hasPrefix("P4USER=") { env.user = parseSetValue(s) }
            else if s.hasPrefix("P4CLIENT=") { env.client = parseSetValue(s) }
            else if s.hasPrefix("P4HOST=") { env.host = parseSetValue(s) }
        }
        for raw in infoR.stdout.split(separator: "\n") {
            let s = String(raw)
            if let v = strip(prefix: "User name: ", from: s) { env.user = v }
            else if let v = strip(prefix: "Client name: ", from: s) { env.client = v }
            else if let v = strip(prefix: "Client host: ", from: s) { env.host = v }
            else if let v = strip(prefix: "Server address: ", from: s) { env.serverAddress = v }
            else if let v = strip(prefix: "Client root: ", from: s) { env.clientRoot = v }
        }
        return (env, nil)
    }

    func listPendingChangelists(env: P4Env) -> ([P4Changelist], String?) {
        var args = ["changes", "-s", "pending", "-l"]
        if !env.user.isEmpty { args += ["-u", env.user] }
        if !env.client.isEmpty { args += ["-c", env.client] }
        let r = Shell.run(p4Binary, args: args, cwd: cwd, env: p4Env)
        if !r.ok {
            return ([], r.stderr.isEmpty ? r.stdout : r.stderr)
        }

        var result: [P4Changelist] = []
        var currentId: String? = nil
        var currentDesc: [String] = []

        func commit() {
            guard let id = currentId else { return }
            let desc = currentDesc.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isMac = desc.contains("Mac 适配") || desc.contains("[Mac")
            result.append(P4Changelist(id: id, description: desc, isMacAdaptation: isMac))
            currentId = nil
            currentDesc = []
        }

        for raw in r.stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(raw)
            if s.hasPrefix("Change ") {
                commit()
                let parts = s.split(separator: " ")
                if parts.count > 1 { currentId = String(parts[1]) }
            } else {
                let trimmed = s.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, currentId != nil {
                    currentDesc.append(trimmed)
                }
            }
        }
        commit()
        return (result, nil)
    }

    /// Creates a pending changelist via `p4 change -i`. Returns new change number.
    func createChangelist(description: String) -> (String?, String?) {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (nil, "changelist description is empty")
        }
        let descBody = trimmed
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "\t\($0)" }
            .joined(separator: "\n")
        let spec = "Change:\tnew\nDescription:\n\(descBody)\n\n"
        let r = Shell.run(p4Binary, args: ["change", "-i"], cwd: cwd, env: p4Env, stdin: spec)
        guard r.ok else {
            let msg = r.stderr.isEmpty ? r.stdout : r.stderr
            return (nil, msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let combined = r.stdout + r.stderr
        guard let id = Self.parseCreatedChangeId(from: combined) else {
            return (nil, "p4 change succeeded but could not parse change number")
        }
        return (id, nil)
    }

    /// Perforce treats %, @, #, * as revision/wildcard specifiers in file args.
    /// Escape them for edit / files / fstat so paths under UserPackages/...@14.0.12 work.
    private static func escapeP4Path(_ path: String) -> String {
        path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "@", with: "%40")
            .replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: "*", with: "%2A")
    }

    func edit(file: String, changelist: String) -> ShellResult {
        var args = ["edit"]
        if !changelist.isEmpty { args += ["-c", changelist] }
        args.append(Self.escapeP4Path(file))
        return Shell.run(p4Binary, args: args, cwd: cwd, env: p4Env)
    }

    /// 只做 checkout 语义的封装：`p4 edit` 成功即已 checkout。
    /// 本 App 不允许 submit / add —— 注入文件归 App 自己的仓库所有。
    func checkout(file: String, changelist: String) -> ShellResult {
        edit(file: file, changelist: changelist)
    }

    /// 批量查询文件的 P4 状态。`-vnet.maxwait=8`：这台服务器偶尔不响应，别让 UI 一直转。
    /// 返回 nil 表示 P4 查询本身失败（连不上 / 认证失败），此时不能下任何结论。
    func fileStates(_ paths: [String]) -> ([String: P4FileState]?, String?) {
        guard !paths.isEmpty else { return ([:], nil) }
        let escapedPaths = paths.map(Self.escapeP4Path)
        let r = Shell.run(p4Binary, args: ["-vnet.maxwait=8", "-ztag", "fstat"] + escapedPaths, cwd: cwd, env: p4Env)
        var result: [String: P4FileState] = [:]
        for p in paths { result[p] = .untracked }

        var current: [String: String] = [:]
        func flush() {
            guard let file = current["clientFile"] else { current = [:]; return }
            if let action = current["action"] {
                result[file] = .opened(change: current["change"] ?? "default", action: action)
            } else if current["headRev"] != nil, current["headAction"] != "delete" {
                result[file] = .tracked
            } else {
                result[file] = .untracked
            }
            current = [:]
        }
        for raw in r.stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty { flush(); continue }
            guard line.hasPrefix("... ") else { continue }
            let body = line.dropFirst(4)
            guard let sp = body.firstIndex(of: " ") else { continue }
            let key = String(body[..<sp]), value = String(body[body.index(after: sp)...])
            if key == "depotFile", current["clientFile"] != nil { flush() }
            current[key] = value
        }
        flush()

        // 连接/认证类失败：stdout 为空且 stderr 里不是单纯的 "no such file"
        let err = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let onlyMissing = err.split(separator: "\n").allSatisfy { $0.contains("no such file") || $0.contains("not in client view") }
        if r.stdout.isEmpty && !err.isEmpty && !onlyMissing {
            return (nil, err.split(separator: "\n").first.map(String.init) ?? err)
        }
        return (result, nil)
    }

    /// 某个 CL 是否还是本 client 的 pending CL（被删/被提交都会返回 false）
    func isPendingChangelist(_ id: String) -> Bool? {
        guard !id.isEmpty, id != "default" else { return true }
        let r = Shell.run(p4Binary, args: ["-vnet.maxwait=8", "-ztag", "describe", "-s", id], cwd: cwd, env: p4Env)
        if r.stdout.contains("... status pending") { return true }
        if r.stdout.contains("... status submitted") || r.stderr.contains("no such changelist") { return false }
        return nil
    }

    /// 该文件是否已在 P4 版本库里被跟踪（决定能不能 `p4 edit`）。
    func isTracked(file: String) -> Bool {
        let r = Shell.run(p4Binary, args: ["files", "-e", Self.escapeP4Path(file)], cwd: cwd, env: p4Env)
        return r.ok && !r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func add(file: String, changelist: String) -> ShellResult {
        var args = ["add"]
        if !changelist.isEmpty { args += ["-c", changelist] }
        args.append(file)
        return Shell.run(p4Binary, args: args, cwd: cwd, env: p4Env)
    }

    private func parseSetValue(_ line: String) -> String {
        let afterEq = line.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
        let firstToken = afterEq.split(separator: " ").first.map(String.init) ?? afterEq
        return firstToken
    }

    private func strip(prefix: String, from s: String) -> String? {
        guard s.hasPrefix(prefix) else { return nil }
        return String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }

    private static func parseCreatedChangeId(from output: String) -> String? {
        for raw in output.split(separator: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Change "), line.hasSuffix(" created.") else { continue }
            let parts = line.split(separator: " ")
            if parts.count >= 2 { return String(parts[1]) }
        }
        return nil
    }
}
