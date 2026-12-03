import Foundation
import AppKit
import CryptoKit
import Darwin

// MARK: - Models

enum TapdItemType: String, Codable, CaseIterable {
    case story
    case task
    case bug
}

struct TapdItem: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var type: String       // "story" | "task" | "bug"
    var name: String
    var status: String
    var owner: String
    var due: String
    var begin: String
    var priority: String
    var leaf: Bool

    var isBug: Bool {
        type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "bug"
    }

    var isDone: Bool {
        TapdStatusCatalog.doneSet.contains(status)
    }

    var isActive: Bool {
        !isDone
    }

    var isStarted: Bool {
        TapdStatusCatalog.doingSet.contains(status)
    }

    var isHold: Bool {
        TapdStatusCatalog.holdSet.contains(status)
    }

    var statusLabel: String {
        if isBug {
            return TapdStatusCatalog.bugStatusMap[status] ?? status
        }
        return TapdStatusCatalog.statusMap[status] ?? status
    }

    var typeLabel: String {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bug": return "缺陷"
        case "task": return "任务"
        default: return "需求"
        }
    }

    var idBadgeText: String {
        if id.count > 6 {
            return "#\(id.suffix(6))"
        }
        return "#\(id)"
    }

    var priorityLabel: String {
        if isBug {
            switch priority.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "fatal", "致命": return "致命"
            case "serious", "严重": return "严重"
            case "urgent", "紧急": return "紧急"
            case "high", "高": return "高"
            default: return ""
            }
        }
        if priority == "High" || priority == "1" || priority == "4" {
            return "P\(priority)"
        }
        return ""
    }

    var opKind: String {
        isStarted ? "done" : "start"
    }

    var opLabel: String {
        isStarted ? "完成" : "开始"
    }

    /// 0 = overdue (<0d), 1 = today (0d), 3 = within week (<=6d), 4 = within 2 weeks (<=14d), -1 = normal/done
    func urgencyTier(today: Date = Date()) -> Int {
        guard isActive, !due.isEmpty else { return -1 }
        guard let dueDate = Self.parseYMD(due) else { return -1 }
        let cal = Calendar.current
        let startToday = cal.startOfDay(for: today)
        let startDue = cal.startOfDay(for: dueDate)
        guard let days = cal.dateComponents([.day], from: startToday, to: startDue).day else {
            return -1
        }
        if days < 0 { return 0 }
        if days == 0 { return 1 }
        if days <= 6 { return 3 }
        if days <= 14 { return 4 }
        return -1
    }

    func tapdWebURL(workspaceId: String) -> URL? {
        let ws = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "54710807"
            : workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        if isBug {
            return URL(string: "https://www.tapd.cn/\(ws)/bugtrace/bugs/view/\(id)")
        }
        let kind = type.lowercased() == "task" ? "tasks" : "stories"
        return URL(string: "https://www.tapd.cn/\(ws)/prong/\(kind)/view/\(id)")
    }

    static func ownerTokens(_ raw: String) -> [String] {
        raw.split(whereSeparator: { ";,；，".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    func ownerMatches(_ configuredOwners: [String]) -> Bool {
        if configuredOwners.isEmpty { return true }
        let mine = Set(Self.ownerTokens(owner))
        if mine.isEmpty { return false }
        return configuredOwners.contains { mine.contains($0) }
    }

    private static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func parseYMD(_ s: String) -> Date? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.count >= 10 ? String(trimmed.prefix(10)) : trimmed
        return ymdFormatter.date(from: prefix)
    }
}

enum TapdStatusCatalog {
    static let statusMap: [String: String] = [
        "status_3": "未开始",
        "developing": "实现中",
        "status_45": "开发中",
        "status_52": "进行中",
        "status_53": "联调中",
        "status_5": "测试中",
        "resolved": "已实现",
        "rejected": "已完成",
        "closed": "结束阶段",
        "status_42": "模块结束",
        "status_51": "关闭",
        "status_22": "挂起",
        "status_47": "方案设计",
        "status_55": "排期中",
        "status_54": "评审中",
        "status_43": "审核中",
        "status_44": "准备开发",
        "status_23": "已评审",
        "status_28": "已确认",
        "status_27": "待确认",
        "status_46": "验收中",
        "planning": "规划中",
        "status_11": "草稿",
        "new": "开始阶段",
        "in_progress": "执行阶段",
        "progressing": "进行中",
        "done": "已完成",
        "open": "未开始",
    ]

    static let bugStatusMap: [String: String] = [
        "new": "新建",
        "in_progress": "处理中",
        "resolved": "已解决",
        "verified": "已验证",
        "closed": "已关闭",
        "rejected": "已拒绝",
        "postponed": "延期",
        "reopening": "重新打开",
    ]

    static let doneSet: Set<String> = [
        "resolved", "rejected", "closed", "status_42", "status_51", "done", "status_9", "verified",
    ]

    static let holdSet: Set<String> = [
        "status_22", "workflow_suspended", "status_10", "Hold", "postponed",
    ]

    static let doingSet: Set<String> = [
        "developing", "status_45", "status_52", "status_53", "status_5",
        "in_progress", "progressing", "status_54", "status_43", "status_38",
        "status_40", "reopening",
    ]
}

// MARK: - P4 Formatter (Exact parity with tapd-widget-p4_2.1.exe P4CopyText)

enum TapdP4Formatter {
    static func isBug(_ type: String) -> Bool {
        type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "bug"
    }

    static func shortId(id: String, workspaceId: String) -> String {
        guard !id.isEmpty else { return "" }
        let ws = workspaceId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ws.isEmpty && id.count > ws.count + 2 {
            let prefix = "11" + ws
            if id.hasPrefix(prefix) {
                let tail = String(id.dropFirst(prefix.count)).drop { $0 == "0" }
                if !tail.isEmpty {
                    return String(tail)
                }
            }
        }
        return id.count <= 7 ? id : String(id.suffix(7))
    }

    static func build(type: String, id: String, name: String, workspaceId: String) -> String {
        let bug = isBug(type)
        let tag = bug ? "BUG" : "STORY"
        let entryType = bug ? "bug" : "story"
        let sid = shortId(id: id, workspaceId: workspaceId)
        return "[\(tag) \(sid)] \(name) entry_type:\(entryType) entry_id:\(id)"
    }
}

// MARK: - Config & Persistence

struct TapdMcpToken: Codable, Equatable, Sendable {
    var client_id: String
    var client_secret: String
    var access_token: String
    var refresh_token: String
    var expires_at: Int64
}

struct TapdConfig: Codable, Equatable, Sendable {
    var workspace_id: String = "54710807"
    var owner: String = ""
    var only_leaf: Bool = true
    var auto_refresh_minutes: Int = 10
    var always_on_top: Bool = true
    var opacity: Double = 0.95
    var collapsed: Bool = false
    var mcp: TapdMcpToken?

    init(
        workspace_id: String = "54710807",
        owner: String = "",
        only_leaf: Bool = true,
        auto_refresh_minutes: Int = 10,
        always_on_top: Bool = true,
        opacity: Double = 0.95,
        collapsed: Bool = false,
        mcp: TapdMcpToken? = nil
    ) {
        self.workspace_id = workspace_id
        self.owner = owner
        self.only_leaf = only_leaf
        self.auto_refresh_minutes = auto_refresh_minutes
        self.always_on_top = always_on_top
        self.opacity = opacity
        self.collapsed = collapsed
        self.mcp = mcp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace_id = try c.decodeIfPresent(String.self, forKey: .workspace_id) ?? "54710807"
        owner = try c.decodeIfPresent(String.self, forKey: .owner) ?? ""
        only_leaf = try c.decodeIfPresent(Bool.self, forKey: .only_leaf) ?? true
        auto_refresh_minutes = try c.decodeIfPresent(Int.self, forKey: .auto_refresh_minutes) ?? 10
        always_on_top = try c.decodeIfPresent(Bool.self, forKey: .always_on_top) ?? true
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.95
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        mcp = try c.decodeIfPresent(TapdMcpToken.self, forKey: .mcp)
    }
}

struct TapdDataCache: Codable, Equatable, Sendable {
    var updated: String = ""
    var items: [TapdItem] = []
}

final class TapdDiskStore: @unchecked Sendable {
    let dirURL: URL
    private let configURL: URL
    private let dataURL: URL
    private let logURL: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    init(baseDir: URL? = nil) {
        let root: URL
        if let baseDir {
            root = baseDir
        } else {
            let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            root = appSup
                .appendingPathComponent("XYY_Mac_Helper", isDirectory: true)
                .appendingPathComponent("tapd", isDirectory: true)
        }
        self.dirURL = root
        self.configURL = root.appendingPathComponent("config.json")
        self.dataURL = root.appendingPathComponent("data.json")
        self.logURL = root.appendingPathComponent("widget.log")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func loadConfig() -> TapdConfig {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: configURL),
              let cfg = try? decoder.decode(TapdConfig.self, from: data) else {
            return TapdConfig()
        }
        return cfg
    }

    func saveConfig(_ cfg: TapdConfig) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(cfg) else { return }
        try? data.write(to: configURL, options: .atomic)
        // Restrict file permissions because OAuth client_secret/tokens reside here.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    func loadData() -> TapdDataCache {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: dataURL),
              let cache = try? decoder.decode(TapdDataCache.self, from: data) else {
            return TapdDataCache()
        }
        return cache
    }

    func saveData(_ cache: TapdDataCache) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(cache) else { return }
        try? data.write(to: dataURL, options: .atomic)
    }

    func log(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) \(message)\n"
        guard let bytes = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: bytes)
                try? handle.close()
            }
        } else {
            try? bytes.write(to: logURL)
        }
    }
}

// MARK: - POSIX Loopback OAuth Callback Server

enum TapdError: LocalizedError {
    case notAuthorized
    case message(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return "未授权：请点击「MCP 授权登录」完成 TAPD 授权"
        case .message(let msg):
            return msg
        }
    }
}

final class LoopbackCallbackServer: @unchecked Sendable {
    private var listenFD: Int32 = -1
    let port: UInt16
    private let stateLock = NSLock()
    private var closed = false

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw TapdError.message("创建本地回调 socket 失败 (errno=\(errno))")
        }
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let err = errno
            Darwin.close(fd)
            throw TapdError.message("绑定本地回调端口失败 (errno=\(err))")
        }

        var outAddr = sockaddr_in()
        var outLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &outAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &outLen)
            }
        }
        guard gotName == 0 else {
            let err = errno
            Darwin.close(fd)
            throw TapdError.message("获取本地回调端口失败 (errno=\(err))")
        }
        guard Darwin.listen(fd, 8) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw TapdError.message("监听本地回调端口失败 (errno=\(err))")
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: outAddr.sin_port)
    }

    var redirectURI: String {
        "http://127.0.0.1:\(port)/callback"
    }

    func close() {
        stateLock.lock()
        defer { stateLock.unlock() }
        if !closed && listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
            closed = true
        }
    }

    deinit {
        close()
    }

    func waitForCode(expectedState: String, timeoutSeconds: TimeInterval = 300) async throws -> String {
        let fdSnapshot: Int32 = stateLock.withLock { listenFD }
        guard fdSnapshot >= 0 else {
            throw TapdError.message("回调监听未启动")
        }
        return try await Task.detached(priority: .userInitiated) {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if Task.isCancelled {
                    throw CancellationError()
                }
                var pfd = pollfd(fd: fdSnapshot, events: Int16(POLLIN), revents: 0)
                let rc = Darwin.poll(&pfd, 1, 200)
                if rc < 0 {
                    if errno == EINTR { continue }
                    throw TapdError.message("已取消授权")
                }
                if rc == 0 {
                    continue
                }
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &clientAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(fdSnapshot, $0, &clientLen)
                    }
                }
                if cfd < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw TapdError.message("已取消授权")
                }
                var buf = [UInt8](repeating: 0, count: 8192)
                let n = Darwin.read(cfd, &buf, buf.count)
                let req = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
                let firstLine = req.split(separator: "\r\n", maxSplits: 1).first ?? Substring("")
                let parts = firstLine.split(separator: " ")
                let target = parts.count >= 2 ? String(parts[1]) : "/"

                // Browsers eagerly fetch /favicon.ico alongside /callback; reply 404 and keep waiting.
                if !target.hasPrefix("/callback") {
                    Self.sendHTTP(fd: cfd, status: "404 Not Found", body: "Not Found")
                    Darwin.close(cfd)
                    continue
                }

                let comps = URLComponents(string: "http://127.0.0.1\(target)")
                let queryItems = comps?.queryItems ?? []
                let code = queryItems.first(where: { $0.name == "code" })?.value ?? ""
                let retState = queryItems.first(where: { $0.name == "state" })?.value ?? ""
                let oauthErr = queryItems.first(where: { $0.name == "error_description" })?.value
                    ?? queryItems.first(where: { $0.name == "error" })?.value

                if let oauthErr, !oauthErr.isEmpty {
                    Self.sendHTTP(
                        fd: cfd,
                        status: "400 Bad Request",
                        body: "<h3>授权失败：\(oauthErr)</h3>"
                    )
                    Darwin.close(cfd)
                    throw TapdError.message("授权失败: \(oauthErr)")
                }
                if !expectedState.isEmpty && !retState.isEmpty && retState != expectedState {
                    Self.sendHTTP(
                        fd: cfd,
                        status: "400 Bad Request",
                        body: "<h3>State 校验失败，请重试授权</h3>"
                    )
                    Darwin.close(cfd)
                    throw TapdError.message("授权回调 state 不匹配")
                }
                if code.isEmpty {
                    Self.sendHTTP(
                        fd: cfd,
                        status: "400 Bad Request",
                        body: "<h3>未拿到授权码，请重试</h3>"
                    )
                    Darwin.close(cfd)
                    throw TapdError.message("未拿到授权码")
                }

                Self.sendHTTP(
                    fd: cfd,
                    status: "200 OK",
                    body: "<h3>授权成功，可以关闭此页面返回 XYY_Mac_Helper</h3>"
                )
                Darwin.close(cfd)
                return code
            }
            throw TapdError.message("MCP 授权超时，请重新登录")
        }.value
    }

    private static func sendHTTP(fd: Int32, status: String, body: String) {
        let bodyData = Array(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Array(header.utf8)
        payload.append(contentsOf: bodyData)
        _ = payload.withUnsafeBytes { ptr in
            Darwin.write(fd, ptr.baseAddress, payload.count)
        }
    }
}

// MARK: - TAPD MCP OAuth & JSON-RPC Client

final class TapdMcpClient: @unchecked Sendable {
    static let endpoint = URL(string: "https://websocket.tapd.cn/mcp/mcp")!
    static let registerURL = URL(string: "https://websocket.tapd.cn/mcp/register")!
    static let authorizeBase = "https://websocket.tapd.cn/mcp/authorize"
    static let tokenURL = URL(string: "https://websocket.tapd.cn/mcp/token")!

    private let store: TapdDiskStore
    private let session: URLSession
    private let callbackLock = NSLock()
    private var activeServer: LoopbackCallbackServer?

    init(store: TapdDiskStore) {
        self.store = store
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: cfg)
    }

    func cancelLogin() {
        callbackLock.lock()
        let srv = activeServer
        activeServer = nil
        callbackLock.unlock()
        srv?.close()
    }

    func login() async throws -> TapdMcpToken {
        cancelLogin()
        let server = try LoopbackCallbackServer()
        callbackLock.withLock { activeServer = server }
        defer {
            callbackLock.withLock {
                if activeServer === server { activeServer = nil }
            }
            server.close()
        }

        let redirectURI = server.redirectURI
        let regBody: [String: Any] = [
            "client_name": "tapd-widget",
            "redirect_uris": [redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "client_secret_post",
            "scope": "user",
        ]
        var regReq = URLRequest(url: Self.registerURL)
        regReq.httpMethod = "POST"
        regReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        regReq.httpBody = try JSONSerialization.data(withJSONObject: regBody)

        let (regData, regResp) = try await session.data(for: regReq)
        guard let httpReg = regResp as? HTTPURLResponse, (200...299).contains(httpReg.statusCode) else {
            let code = (regResp as? HTTPURLResponse)?.statusCode ?? -1
            throw TapdError.message("客户端注册失败 HTTP \(code)")
        }
        guard let clientObj = try? JSONSerialization.jsonObject(with: regData) as? [String: Any],
              let clientId = Self.stringValue(clientObj["client_id"]), !clientId.isEmpty else {
            throw TapdError.message("客户端注册响应异常")
        }
        let clientSecret = Self.stringValue(clientObj["client_secret"]) ?? ""

        let verifier = Self.randomVerifier()
        let challengeData = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = Self.base64URL(challengeData)
        let state = String(UInt32.random(in: 100_000...999_999_999))

        let authURLString =
            "\(Self.authorizeBase)?response_type=code"
            + "&client_id=\(Self.formEncode(clientId))"
            + "&redirect_uri=\(Self.formEncode(redirectURI))"
            + "&scope=user"
            + "&state=\(state)"
            + "&code_challenge=\(Self.formEncode(challenge))"
            + "&code_challenge_method=S256"

        guard let authURL = URL(string: authURLString) else {
            throw TapdError.message("构造授权地址失败")
        }
        await MainActor.run {
            _ = NSWorkspace.shared.open(authURL)
        }

        let code = try await server.waitForCode(expectedState: state, timeoutSeconds: 300)

        let tokenParams: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("client_id", clientId),
            ("client_secret", clientSecret),
            ("redirect_uri", redirectURI),
            ("code_verifier", verifier),
        ]
        var tokReq = URLRequest(url: Self.tokenURL)
        tokReq.httpMethod = "POST"
        tokReq.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        tokReq.httpBody = Data(Self.encodeForm(tokenParams).utf8)

        let (tokData, _) = try await session.data(for: tokReq)
        let tokText = String(data: tokData, encoding: .utf8) ?? ""
        guard let tokObj = try? JSONSerialization.jsonObject(with: tokData) as? [String: Any],
              let accessToken = Self.stringValue(tokObj["access_token"]), !accessToken.isEmpty else {
            throw TapdError.message("换 token 失败: \(String(tokText.prefix(160)))")
        }

        let expiresIn = Self.doubleValue(tokObj["expires_in"])
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let expiresAt = nowMs + Int64(expiresIn > 0 ? expiresIn : 3600) * 1000
        let mcp = TapdMcpToken(
            client_id: clientId,
            client_secret: clientSecret,
            access_token: accessToken,
            refresh_token: Self.stringValue(tokObj["refresh_token"]) ?? "",
            expires_at: expiresAt
        )
        var cfg = store.loadConfig()
        cfg.mcp = mcp
        store.saveConfig(cfg)
        store.log("token: OAuth 登录成功")
        return mcp
    }

    func ensureValidToken(_ config: inout TapdConfig) async throws -> String {
        guard var m = config.mcp, !m.access_token.isEmpty else {
            store.log("token: 无 mcp 配置")
            throw TapdError.notAuthorized
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if m.expires_at > nowMs + 60_000 {
            return m.access_token
        }
        if m.refresh_token.isEmpty {
            store.log("token: 过期且无 refresh_token")
            throw TapdError.message("授权已过期，请重新 MCP 授权登录")
        }

        let params: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", m.refresh_token),
            ("client_id", m.client_id),
            ("client_secret", m.client_secret),
        ]
        var req = URLRequest(url: Self.tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(Self.encodeForm(params).utf8)

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let body = String(data: data, encoding: .utf8) ?? ""
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = Self.stringValue(obj["access_token"]), !newAccess.isEmpty else {
            store.log("token: refresh 失败 HTTP \(status) \(String(body.prefix(160)))")
            throw TapdError.message("Token 刷新失败（HTTP \(status)），请重新授权")
        }

        m.access_token = newAccess
        if let newRefresh = Self.stringValue(obj["refresh_token"]), !newRefresh.isEmpty {
            m.refresh_token = newRefresh
        }
        let expiresIn = Self.doubleValue(obj["expires_in"])
        m.expires_at = nowMs + Int64(expiresIn > 0 ? expiresIn : 3600) * 1000
        config.mcp = m
        store.saveConfig(config)
        store.log("token: refresh 成功")
        return newAccess
    }

    func callTool(token: String, name: String, arguments: [String: Any]) async throws -> Any {
        let rid = Int.random(in: 1000...999_999)
        let initPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": rid,
            "method": "initialize",
            "params": [
                "protocolVersion": "2025-03-26",
                "capabilities": [String: Any](),
                "clientInfo": ["name": "tapd-widget", "version": "1.0"],
            ],
        ]
        var initReq = URLRequest(url: Self.endpoint)
        initReq.httpMethod = "POST"
        initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        initReq.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        initReq.httpBody = try JSONSerialization.data(withJSONObject: initPayload)

        let (initData, initResp) = try await session.data(for: initReq)
        guard let httpInit = initResp as? HTTPURLResponse else {
            throw TapdError.message("MCP 初始化无响应")
        }
        if httpInit.statusCode == 401 {
            throw TapdError.message("授权已失效 (HTTP 401)，请重新 MCP 授权登录")
        }
        guard (200...299).contains(httpInit.statusCode) else {
            let txt = String(data: initData, encoding: .utf8) ?? ""
            throw TapdError.message("MCP 初始化失败 HTTP \(httpInit.statusCode): \(String(txt.prefix(120)))")
        }
        let sessionId = httpInit.value(forHTTPHeaderField: "mcp-session-id") ?? ""

        let callPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": rid + 1,
            "method": "tools/call",
            "params": [
                "name": name,
                "arguments": arguments,
            ],
        ]
        var callReq = URLRequest(url: Self.endpoint)
        callReq.httpMethod = "POST"
        callReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        callReq.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        callReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if !sessionId.isEmpty {
            callReq.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id")
        }
        callReq.httpBody = try JSONSerialization.data(withJSONObject: callPayload)

        let (callData, callResp) = try await session.data(for: callReq)
        guard let httpCall = callResp as? HTTPURLResponse else {
            throw TapdError.message("MCP 调用无响应")
        }
        if httpCall.statusCode == 401 {
            throw TapdError.message("授权已失效 (HTTP 401)，请重新 MCP 授权登录")
        }
        let body = String(data: callData, encoding: .utf8) ?? ""
        return try Self.parseMcpResponseBody(body)
    }

    static func parseMcpResponseBody(_ body: String) throws -> Any {
        var jsonText = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if jsonText.contains("data:") {
            let dataPayloads = body
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("data:") }
                .map { String($0.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0 != "[DONE]" }
            if let lastJSON = dataPayloads.reversed().first(where: { $0.first == "{" || $0.first == "[" }) {
                jsonText = lastJSON
            } else if !dataPayloads.isEmpty {
                jsonText = dataPayloads.joined()
            }
        }
        guard let rawData = jsonText.data(using: .utf8),
              let envelope = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw TapdError.message("MCP 响应解析失败: \(String(jsonText.prefix(160)))")
        }
        if let errObj = envelope["error"] as? [String: Any] {
            let msg = stringValue(errObj["message"]) ?? "MCP 错误"
            throw TapdError.message(msg)
        }
        guard let resultObj = envelope["result"] as? [String: Any] else {
            return envelope
        }
        let isErr = (resultObj["isError"] as? Bool) ?? false
        var chunks: [String] = []
        if let contentArr = resultObj["content"] as? [[String: Any]] {
            for entry in contentArr {
                if let txt = stringValue(entry["text"]), !txt.isEmpty {
                    chunks.append(txt)
                }
            }
        }
        let combined = chunks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var parsed: Any = ["raw": combined]
        if let cData = combined.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: cData) {
            parsed = obj
        }
        if isErr {
            if let dict = parsed as? [String: Any] {
                let msg = stringValue(dict["info"]) ?? stringValue(dict["message"]) ?? String(combined.prefix(160))
                throw TapdError.message(msg)
            }
            throw TapdError.message(String(combined.prefix(160)))
        }
        return parsed
    }

    func fetchAll(config: inout TapdConfig) async throws -> [TapdItem] {
        let token = try await ensureValidToken(&config)

        if config.workspace_id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let projRes = try await callTool(token: token, name: "get_user_participant_projects", arguments: [:])
            let projDict = projRes as? [String: Any]
            let projects = Self.arrayValue(projDict?["data"])
            if projects.count == 1, let pid = Self.stringValue(projects[0]["id"]), !pid.isEmpty {
                config.workspace_id = pid
                store.saveConfig(config)
            } else if projects.count > 1 {
                let preview = projects.prefix(6).map {
                    let id = Self.stringValue($0["id"]) ?? "?"
                    let name = Self.stringValue($0["name"]) ?? "?"
                    return "\(id)(\(name))"
                }.joined(separator: " / ")
                throw TapdError.message("你在多个项目中，请先在设置里填 workspace_id：\(preview)")
            } else {
                throw TapdError.message("未找到参与的项目，请在设置里填写 workspace_id")
            }
        }

        if config.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let me = try? await callTool(token: token, name: "get_current_user", arguments: [:]) as? [String: Any] {
                let dataDict = me["data"] as? [String: Any]
                let nick = Self.stringValue(me["nick"]) ?? Self.stringValue(dataDict?["nick"]) ?? ""
                if !nick.isEmpty {
                    config.owner = nick
                    store.saveConfig(config)
                }
            }
        }

        let ws = config.workspace_id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "54710807" : config.workspace_id
        let owners = TapdItem.ownerTokens(config.owner)
        var collected: [TapdItem] = []

        for entity in ["stories", "tasks"] {
            let kindKey = entity == "tasks" ? "Task" : "Story"
            var opts: [String: Any] = [
                "entity_type": entity,
                "fields": "id,name,status,owner,priority,begin,due,children_id",
                "limit": 200,
            ]
            if !config.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                opts["owner"] = config.owner
            }
            let res = try await callTool(token: token, name: "get_stories_or_tasks", arguments: [
                "workspace_id": ws,
                "options": opts,
            ])
            let rows = Self.extractRows(from: res)
            for raw in rows {
                let obj = (raw[kindKey] as? [String: Any]) ?? raw
                let id = Self.stringValue(obj["id"]) ?? ""
                guard !id.isEmpty else { continue }
                let rowOwner = Self.stringValue(obj["owner"]) ?? ""
                let children = (Self.stringValue(obj["children_id"]) ?? "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "| "))
                let item = TapdItem(
                    id: id,
                    type: entity == "tasks" ? "task" : "story",
                    name: Self.stringValue(obj["name"]) ?? "",
                    status: Self.stringValue(obj["status"]) ?? "",
                    owner: rowOwner,
                    due: Self.stringValue(obj["due"]) ?? "",
                    begin: Self.stringValue(obj["begin"]) ?? "",
                    priority: Self.stringValue(obj["priority"]) ?? "",
                    leaf: children.isEmpty
                )
                if item.ownerMatches(owners) {
                    collected.append(item)
                }
            }
        }

        do {
            var bugOpts: [String: Any] = [
                "fields": "id,title,status,current_owner,priority_label,priority,severity,deadline",
                "limit": 200,
            ]
            if !config.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                bugOpts["current_owner"] = config.owner
            }
            let bugRes = try await callTool(token: token, name: "get_bug", arguments: [
                "workspace_id": ws,
                "options": bugOpts,
            ])
            for raw in Self.extractRows(from: bugRes) {
                let obj = (raw["Bug"] as? [String: Any]) ?? raw
                let id = Self.stringValue(obj["id"]) ?? ""
                guard !id.isEmpty else { continue }
                let prio = Self.stringValue(obj["priority_label"])
                    ?? Self.stringValue(obj["severity"])
                    ?? Self.stringValue(obj["priority"])
                    ?? ""
                let item = TapdItem(
                    id: id,
                    type: "bug",
                    name: Self.stringValue(obj["title"]) ?? Self.stringValue(obj["name"]) ?? "",
                    status: Self.stringValue(obj["status"]) ?? "",
                    owner: Self.stringValue(obj["current_owner"]) ?? Self.stringValue(obj["owner"]) ?? "",
                    due: Self.stringValue(obj["deadline"]) ?? "",
                    begin: "",
                    priority: prio,
                    leaf: true
                )
                if item.ownerMatches(owners) {
                    collected.append(item)
                }
            }
        } catch {
            store.log("fetch bugs: \(error.localizedDescription)")
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy/M/d HH:mm"
        let cache = TapdDataCache(updated: fmt.string(from: Date()), items: collected)
        store.saveData(cache)
        return collected
    }

    func setStatus(config: inout TapdConfig, id: String, type: String, action: String) async throws -> String {
        let targetStatus: String
        let tool: String
        let entityType: String?
        switch (type.lowercased(), action) {
        case ("story", "start"):
            tool = "update_story_or_task"; targetStatus = "developing"; entityType = "stories"
        case ("story", "done"):
            tool = "update_story_or_task"; targetStatus = "resolved"; entityType = "stories"
        case ("task", "start"):
            tool = "update_story_or_task"; targetStatus = "progressing"; entityType = "tasks"
        case ("task", "done"):
            tool = "update_story_or_task"; targetStatus = "done"; entityType = "tasks"
        case ("bug", "start"):
            tool = "update_bug"; targetStatus = "in_progress"; entityType = nil
        case ("bug", "done"):
            tool = "update_bug"; targetStatus = "resolved"; entityType = nil
        default:
            throw TapdError.message("不支持的操作")
        }

        let token = try await ensureValidToken(&config)
        let ws = config.workspace_id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "54710807" : config.workspace_id
        var opts: [String: Any] = [
            "id": id,
            "status": targetStatus,
        ]
        if let entityType {
            opts["entity_type"] = entityType
        }
        _ = try await callTool(token: token, name: tool, arguments: [
            "workspace_id": ws,
            "options": opts,
        ])
        return targetStatus
    }

    // MARK: JSON helpers

    private static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func doubleValue(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String, let d = Double(s) { return d }
        return 0
    }

    private static func arrayValue(_ v: Any?) -> [[String: Any]] {
        (v as? [[String: Any]]) ?? []
    }

    private static func extractRows(from response: Any) -> [[String: Any]] {
        if let arr = response as? [[String: Any]] { return arr }
        if let dict = response as? [String: Any] {
            if let arr = dict["data"] as? [[String: Any]] { return arr }
            if let arr = dict["items"] as? [[String: Any]] { return arr }
        }
        return []
    }

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/?:@#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func encodeForm(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
    }
}

// MARK: - Observable Store

enum TapdFilterMode: String, CaseIterable, Identifiable {
    case active
    case story
    case task
    case bug
    case overdue
    case all

    var id: String { rawValue }
    var title: String {
        switch self {
        case .active: return "进行中"
        case .story: return "需求"
        case .task: return "任务"
        case .bug: return "缺陷"
        case .overdue: return "逾期"
        case .all: return "全部"
        }
    }
}

@MainActor
final class TapdStore: ObservableObject {
    @Published var config: TapdConfig
    @Published var items: [TapdItem]
    @Published var updatedAt: String
    @Published var isRefreshing = false
    @Published var isLoggingIn = false
    @Published var busyItemIds: Set<String> = []
    @Published var toastMessage: String?
    @Published var lastError: String?

    private let disk: TapdDiskStore
    private let client: TapdMcpClient
    private var autoTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init(disk: TapdDiskStore = TapdDiskStore()) {
        self.disk = disk
        self.client = TapdMcpClient(store: disk)
        self.config = disk.loadConfig()
        let cache = disk.loadData()
        self.items = cache.items
        self.updatedAt = cache.updated
        scheduleAutoRefresh()
    }

    var isAuthorized: Bool {
        !(config.mcp?.access_token.isEmpty ?? true)
    }

    var activeCount: Int {
        let owners = TapdItem.ownerTokens(config.owner)
        return items.filter { item in
            item.isActive
                && item.ownerMatches(owners)
                && (!config.only_leaf || item.leaf)
        }.count
    }

    func filteredItems(filter: TapdFilterMode, query: String) -> [TapdItem] {
        let today = Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let todayStr = f.string(from: today)

        let owners = TapdItem.ownerTokens(config.owner)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = items.filter { item in
            guard item.ownerMatches(owners) else { return false }
            if config.only_leaf && !item.leaf { return false }
            switch filter {
            case .active:
                guard item.isActive else { return false }
            case .story:
                guard item.isActive && item.type == "story" else { return false }
            case .task:
                guard item.isActive && item.type == "task" else { return false }
            case .bug:
                guard item.isActive && item.type == "bug" else { return false }
            case .overdue:
                guard item.isActive && !item.due.isEmpty && item.due.compare(todayStr) == .orderedAscending else {
                    return false
                }
            case .all:
                break
            }
            if !q.isEmpty {
                let hay = "\(item.id) \(item.name) \(item.statusLabel) \(item.owner)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }

        // Active items sorted by urgency first, then due date, then id desc; done items after active.
        return filtered.sorted { a, b in
            if a.isActive != b.isActive { return a.isActive }
            let ua = a.urgencyTier(today: today)
            let ub = b.urgencyTier(today: today)
            let ra = ua >= 0 ? ua : 99
            let rb = ub >= 0 ? ub : 99
            if ra != rb { return ra < rb }
            if a.due != b.due {
                if a.due.isEmpty { return false }
                if b.due.isEmpty { return true }
                return a.due < b.due
            }
            return a.id > b.id
        }
    }

    func saveConfig(_ next: TapdConfig, reloadAfter: Bool = false) {
        config = next
        disk.saveConfig(next)
        scheduleAutoRefresh()
        if reloadAfter && isAuthorized {
            refresh(fromUser: true)
        }
    }

    func startLogin() {
        guard !isLoggingIn else { return }
        isLoggingIn = true
        lastError = nil
        showToast("授权中... 请在浏览器完成 TAPD 登录")
        Task {
            do {
                _ = try await client.login()
                self.config = self.disk.loadConfig()
                self.isLoggingIn = false
                self.showToast("TAPD 授权成功")
                self.refresh(fromUser: true)
            } catch is CancellationError {
                self.isLoggingIn = false
                self.showToast("已取消授权")
            } catch {
                self.isLoggingIn = false
                let msg = error.localizedDescription
                self.lastError = msg
                self.showToast("授权失败: \(msg)")
            }
        }
    }

    func cancelLogin() {
        client.cancelLogin()
        isLoggingIn = false
        showToast("已取消授权")
    }

    func refresh(fromUser: Bool = false) {
        guard !isRefreshing else { return }
        guard isAuthorized else {
            if fromUser {
                showToast("未授权：请先点击「MCP 授权登录」")
            }
            return
        }
        isRefreshing = true
        if fromUser { lastError = nil }
        disk.log("refresh: 开始 (fromUser=\(fromUser))")
        Task {
            var cfgSnapshot = self.config
            do {
                let fetched = try await client.fetchAll(config: &cfgSnapshot)
                self.config = cfgSnapshot
                let cache = self.disk.loadData()
                self.items = fetched
                self.updatedAt = cache.updated
                self.isRefreshing = false
                self.lastError = nil
                if fromUser { self.showToast("已刷新（共 \(fetched.count) 条）") }
                self.disk.log("refresh: 完成 count=\(fetched.count)")
            } catch {
                self.config = cfgSnapshot
                self.isRefreshing = false
                let msg = error.localizedDescription
                self.lastError = msg
                self.disk.log("refresh error: \(msg)")
                if fromUser { self.showToast("刷新失败: \(msg)") }
            }
        }
    }

    func performOp(item: TapdItem) {
        guard !busyItemIds.contains(item.id) else { return }
        guard isAuthorized else {
            showToast("未授权：请先到设置完成 MCP 授权登录")
            return
        }
        let action = item.opKind
        busyItemIds.insert(item.id)
        Task {
            var cfgSnapshot = self.config
            do {
                let newStatus = try await client.setStatus(
                    config: &cfgSnapshot,
                    id: item.id,
                    type: item.type,
                    action: action
                )
                self.config = cfgSnapshot
                if let idx = self.items.firstIndex(where: { $0.id == item.id && $0.type == item.type }) {
                    self.items[idx].status = newStatus
                    let fmt = DateFormatter()
                    fmt.dateFormat = "yyyy/M/d HH:mm"
                    let stamp = fmt.string(from: Date())
                    self.updatedAt = stamp
                    self.disk.saveData(TapdDataCache(updated: stamp, items: self.items))
                }
                self.busyItemIds.remove(item.id)
                self.showToast(action == "start" ? "已标记开始" : "已标记完成")
                self.refresh(fromUser: false)
            } catch {
                self.busyItemIds.remove(item.id)
                let msg = error.localizedDescription
                self.lastError = msg
                self.showToast("操作失败: \(msg)")
            }
        }
    }

    @discardableResult
    func copyP4(item: TapdItem) -> String {
        let text = TapdP4Formatter.build(
            type: item.type,
            id: item.id,
            name: item.name,
            workspaceId: config.workspace_id
        )
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showToast("已复制 P4 信息")
        return text
    }

    func scheduleAutoRefresh() {
        autoTask?.cancel()
        let mins = config.auto_refresh_minutes
        guard mins > 0 else { return }
        autoTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(mins * 60))
                if Task.isCancelled { break }
                self?.refresh(fromUser: false)
            }
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }
}
