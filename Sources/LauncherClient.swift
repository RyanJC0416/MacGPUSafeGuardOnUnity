import Foundation
import SwiftUI
import AppKit

// MARK: - 打包版客户端数据模型（与 Resources/launcher/xyy_launcher.py 对齐）

struct LauncherLocalInfo: Codable, Equatable, Sendable {
    let repo_dir: String
    let exists: Bool
    let has_files: Bool?
    let is_svn: Bool
    let has_manifest: Bool?
    let revision: String
    let pending_revision: String?
    let pending_bytes: Int64?
    let url: String
    let exec_path: String
    let exec_exists: Bool
    let size_mb: Int
}

struct LauncherStatusResult: Codable, Equatable, Sendable {
    let success: Bool
    let config_path: String
    let config_exists: Bool
    let remote_url: String
    let default_branch: String
    let exec_path: String
    let concurrency: Int?
    let svn_available: Bool
    let svn_bin: String
    let svn_version: String
    let crossover_installed: Bool
    let crossover_version: String
    let bottles: [String]
    let bottle_name: String
    let bottle_exists: Bool
    let storage_root: String
    let branch: String
    let local: LauncherLocalInfo
    let running: Bool
    let running_pids: [Int]
    let player_log_path: String
}

struct LauncherBranchItem: Codable, Identifiable, Hashable, Sendable {
    let name: String
    let path: String
    let remote_url: String
    var id: String { path }
}

struct LauncherBranchesResult: Codable, Sendable {
    let success: Bool
    let items: [LauncherBranchItem]
    let count: Int
}

struct LauncherRevisionItem: Codable, Identifiable, Hashable, Sendable {
    let revision: String
    let build_type: String?
    let changelist: String?
    let changelist_time: String?
    let tag: String?
    let author: String
    let date: String
    let message: String
    let total_bytes: Int64?
    let delta_bytes: Int64?
    var id: String { revision }

    var isDev: Bool {
        if let bt = build_type?.lowercased(), !bt.isEmpty {
            return bt == "development"
        }
        return message.lowercased().hasPrefix("w_dev")
    }

    var isRelease: Bool {
        if let bt = build_type?.lowercased(), !bt.isEmpty {
            return bt == "release"
        }
        return message.lowercased().hasPrefix("w_r_")
    }

    var isDaily: Bool {
        (tag ?? "").lowercased() == "daily"
    }
}

struct LauncherRevisionsResult: Codable, Sendable {
    let success: Bool
    let branch: String
    let latest_revision: String?
    let latest_by_type: [String: String]?
    let items: [LauncherRevisionItem]
    let count: Int
}

struct LauncherSimpleResult: Codable, Sendable {
    let success: Bool
    let message: String?
    let error: String?
    let killed: Int?
}

struct LauncherPlayerLogResult: Codable, Sendable {
    let success: Bool
    let path: String
    let content: String
}

struct LauncherLogEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    let level: String
    let message: String
    let ts: String

    var color: Color {
        switch level.uppercased() {
        case "OK": return .green
        case "WARN": return .orange
        case "FAIL", "ERROR": return .red
        case "RAW": return .secondary
        default: return .primary
        }
    }
}

private struct LauncherStreamEnvelope: Decodable {
    let event: String
    let ts: String?
    let level: String?
    let message: String?
    let success: Bool?
    let error: String?
    let stage: String?
    let done_files: Int?
    let total_files: Int?
    let item_unit: String?
    let done_bytes: Int64?
    let total_bytes: Int64?
    let fraction: Double?
    let speed_mb_s: Double?
    let eta_sec: Int?
    let current_file: String?
}

// MARK: - 进程桥接（JSON + 流式事件 + 中止）

final class LauncherBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var activeProcess: Process?

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    static func scriptPath() -> String? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("launcher/xyy_launcher.py"),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled.path
        }
        let devFallback = FileManager.default.currentDirectoryPath + "/Resources/launcher/xyy_launcher.py"
        if FileManager.default.fileExists(atPath: devFallback) {
            return devFallback
        }
        return nil
    }

    func runJSON<T: Decodable>(
        _ type: T.Type,
        workspace: String,
        subcommandArgs: [String]
    ) async throws -> T {
        guard let script = Self.scriptPath() else {
            throw NSError(domain: "XYYLauncher", code: 1, userInfo: [NSLocalizedDescriptionKey: "App 包内缺少 launcher/xyy_launcher.py"])
        }
        let args = ["-u", script, "--workspace", workspace] + subcommandArgs
        let outData: Data = try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = args
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            let err = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                if let simple = try? JSONDecoder().decode(LauncherSimpleResult.self, from: out),
                   let msg = simple.error ?? simple.message, !msg.isEmpty {
                    throw NSError(domain: "XYYLauncher", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])
                }
                let txt = String(data: err, encoding: .utf8) ?? String(data: out, encoding: .utf8) ?? "打包版命令执行失败"
                throw NSError(domain: "XYYLauncher", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: txt.trimmingCharacters(in: .whitespacesAndNewlines)])
            }
            return out
        }.value

        return try JSONDecoder().decode(T.self, from: outData)
    }

    func runStream(
        workspace: String,
        subcommandArgs: [String],
        onLine: @escaping @Sendable (String) -> Void
    ) async -> Int32 {
        guard let script = Self.scriptPath() else {
            onLine(#"{"event":"result","success":false,"message":"App 包内缺少 launcher/xyy_launcher.py"}"#)
            return 1
        }
        let args = ["-u", script, "--workspace", workspace] + subcommandArgs
        return await Task.detached(priority: .userInitiated) { [weak self] () -> Int32 in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = args
            let outPipe = Pipe()
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = outPipe
            proc.standardError = outPipe

            self?.withLock { self?.activeProcess = proc }
            do {
                try proc.run()
            } catch {
                self?.withLock { self?.activeProcess = nil }
                onLine(#"{"event":"result","success":false,"message":"启动子进程失败"}"#)
                return 1
            }

            let handle = outPipe.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: 0..<nl)
                    buffer.removeSubrange(0...nl)
                    if let text = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\r")),
                       !text.isEmpty {
                        onLine(text)
                    }
                }
            }
            if !buffer.isEmpty,
               let tail = String(data: buffer, encoding: .utf8)?.trimmingCharacters(in: .newlines),
               !tail.isEmpty {
                onLine(tail)
            }
            proc.waitUntilExit()
            let code = proc.terminationStatus
            self?.withLock { self?.activeProcess = nil }
            return code
        }.value
    }

    func cancelActive() {
        let proc = withLock { activeProcess }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

// MARK: - 主状态管理（LauncherStore · 默认 Apple Silicon 最高性能档位）

@MainActor
final class LauncherStore: ObservableObject {
    @Published var status: LauncherStatusResult? = nil
    @Published var branches: [LauncherBranchItem] = []
    @Published var revisions: [LauncherRevisionItem] = []

    @Published var selectedBranch: String = "trunk"
    @Published var selectedRevision: String = ""
    @Published var storageRoot: String = "" {
        didSet { UserDefaults.standard.set(storageRoot, forKey: "xyy.launcher.storageRoot") }
    }

    // CrossOver 高性能默认档位（D3DMetal + MetalFX + MSync + Rosetta AVX2 + 1x 1080p）
    @Published var bottleName: String = "XYY_Client" {
        didSet { UserDefaults.standard.set(bottleName, forKey: "xyy.launcher.bottleName") }
    }
    @Published var graphicsBackend: String = "d3dmetal" {
        didSet { UserDefaults.standard.set(graphicsBackend, forKey: "xyy.launcher.graphicsBackend") }
    }
    @Published var enableMSync: Bool = true {
        didSet { UserDefaults.standard.set(enableMSync, forKey: "xyy.launcher.enableMSync") }
    }
    @Published var enableMetalFX: Bool = true {
        didSet { UserDefaults.standard.set(enableMetalFX, forKey: "xyy.launcher.enableMetalFX") }
    }
    @Published var enableAVX: Bool = true {
        didSet { UserDefaults.standard.set(enableAVX, forKey: "xyy.launcher.enableAVX") }
    }
    @Published var enableMetalHud: Bool = false {
        didSet { UserDefaults.standard.set(enableMetalHud, forKey: "xyy.launcher.enableMetalHud") }
    }
    @Published var highResMode: Bool = false {
        didSet { UserDefaults.standard.set(highResMode, forKey: "xyy.launcher.highResMode") }
    }
    @Published var unityGfxApi: String = "auto" {
        didSet { UserDefaults.standard.set(unityGfxApi, forKey: "xyy.launcher.unityGfxApi") }
    }
    @Published var windowMode: String = "900p" {
        didSet { UserDefaults.standard.set(windowMode, forKey: "xyy.launcher.windowMode") }
    }
    @Published var extraArgs: String = "" {
        didSet { UserDefaults.standard.set(extraArgs, forKey: "xyy.launcher.extraArgs") }
    }

    @Published var loadingStatus: Bool = false
    @Published var loadingRevisions: Bool = false
    @Published var isRunningTask: Bool = false
    @Published var currentTaskTitle: String = ""
    @Published var lastSuccess: Bool? = nil
    @Published var lastMessage: String? = nil

    // 实时同步进度条状态
    @Published var progressStage: String = ""
    @Published var progressFraction: Double? = nil
    @Published var progressDoneFiles: Int = 0
    @Published var progressTotalFiles: Int = 0
    @Published var progressItemUnit: String = "文件"
    @Published var progressDoneBytes: Int64 = 0
    @Published var progressTotalBytes: Int64 = 0
    @Published var progressSpeedMBs: Double = 0
    @Published var progressEtaSec: Int = -1
    @Published var progressCurrentFile: String = ""

    @Published var logs: [LauncherLogEntry] = []
    @Published var showLogDrawer: Bool = false
    @Published var playerLogContent: String = ""
    @Published var playerLogPath: String = ""

    @Published var noticeMessage: String? = nil
    @Published var noticeIsError: Bool = false

    private let bridge = LauncherBridge()
    private var noticeTask: Task<Void, Never>?
    private static let maxLogs = 600

    init() {
        let d = UserDefaults.standard
        if let v = d.string(forKey: "xyy.launcher.storageRoot") { storageRoot = v }
        if let v = d.string(forKey: "xyy.launcher.bottleName"), !v.isEmpty { bottleName = v }
        if let v = d.string(forKey: "xyy.launcher.graphicsBackend"), !v.isEmpty { graphicsBackend = v }
        if d.object(forKey: "xyy.launcher.enableMSync") != nil { enableMSync = d.bool(forKey: "xyy.launcher.enableMSync") }
        if d.object(forKey: "xyy.launcher.enableMetalFX") != nil { enableMetalFX = d.bool(forKey: "xyy.launcher.enableMetalFX") }
        if d.object(forKey: "xyy.launcher.enableAVX") != nil { enableAVX = d.bool(forKey: "xyy.launcher.enableAVX") }
        if d.object(forKey: "xyy.launcher.enableMetalHud") != nil { enableMetalHud = d.bool(forKey: "xyy.launcher.enableMetalHud") }
        if d.object(forKey: "xyy.launcher.highResMode") != nil { highResMode = d.bool(forKey: "xyy.launcher.highResMode") }
        if let v = d.string(forKey: "xyy.launcher.unityGfxApi"), !v.isEmpty { unityGfxApi = v }
        if let v = d.string(forKey: "xyy.launcher.windowMode"), !v.isEmpty { windowMode = v }
        if let v = d.string(forKey: "xyy.launcher.extraArgs") { extraArgs = v }
    }

    var isGameRunning: Bool { status?.running ?? false }
    var isInstalled: Bool { status?.local.exec_exists ?? false }
    var hasLocalFiles: Bool {
        (status?.local.has_files ?? false)
            || isInstalled
            || (status?.local.pending_bytes ?? 0) > 0
            || (status?.local.has_manifest ?? false)
    }
    var currentLocalRevision: String { status?.local.revision ?? "" }

    var perfPresetSummary: String {
        var parts = [graphicsBackend.uppercased()]
        if graphicsBackend == "d3dmetal" && enableMetalFX { parts.append("MetalFX") }
        if enableMSync { parts.append("MSync") }
        if enableAVX { parts.append("AVX2") }
        parts.append(highResMode ? "Retina" : "1x")
        return parts.joined(separator: " · ")
    }

    var progressDetailText: String {
        var parts: [String] = []
        if let frac = progressFraction, frac >= 0 {
            parts.append(String(format: "%.1f%%", min(max(frac, 0), 1) * 100.0))
        }
        if progressTotalBytes > 0 {
            parts.append("\(Self.formatBytes(progressDoneBytes)) / \(Self.formatBytes(progressTotalBytes))")
        } else if progressDoneBytes > 0 {
            parts.append("已同步 \(Self.formatBytes(progressDoneBytes))")
        }
        let unit = progressItemUnit.isEmpty ? "文件" : progressItemUnit
        if progressTotalFiles > 0 {
            parts.append("\(progressDoneFiles) / \(progressTotalFiles) \(unit)")
        } else if progressDoneFiles > 0 {
            parts.append("\(progressDoneFiles) \(unit)")
        }
        if progressSpeedMBs > 0.05 {
            parts.append(String(format: "%.1f MB/s", progressSpeedMBs))
        }
        if progressEtaSec > 0 {
            let m = progressEtaSec / 60
            let s = progressEtaSec % 60
            parts.append(m > 0 ? "约剩 \(m)m\(s)s" : "约剩 \(s)s")
        }
        return parts.isEmpty ? "正在连接分发服务并计算差异…" : parts.joined(separator: " · ")
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 { return String(format: "%.2f GB", gb) }
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.1f MB", mb)
    }

    private func resetProgress() {
        progressStage = ""
        progressFraction = nil
        progressDoneFiles = 0
        progressTotalFiles = 0
        progressItemUnit = "文件"
        progressDoneBytes = 0
        progressTotalBytes = 0
        progressSpeedMBs = 0
        progressEtaSec = -1
        progressCurrentFile = ""
    }

    func applyBestPerformancePreset() {
        graphicsBackend = "d3dmetal"
        enableMSync = true
        enableMetalFX = true
        enableAVX = true
        highResMode = false
        windowMode = "900p"
        unityGfxApi = "auto"
        showNotice("已恢复 Apple Silicon 最高性能推荐档位（D3DMetal + MetalFX + MSync + AVX2 + 16:9 900p）", isError: false)
    }

    func showNotice(_ message: String, isError: Bool = false) {
        noticeMessage = message
        noticeIsError = isError
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            if !Task.isCancelled {
                self?.noticeMessage = nil
            }
        }
    }

    func appendLog(level: String, message: String, ts: String? = nil) {
        logs.append(LauncherLogEntry(level: level, message: message, ts: ts ?? Self.nowString()))
        if logs.count > Self.maxLogs {
            logs.removeFirst(logs.count - Self.maxLogs)
        }
    }

    func clearLogs() {
        logs.removeAll()
        lastSuccess = nil
        lastMessage = nil
    }

    func cancelActiveTask() {
        bridge.cancelActive()
        appendLog(level: "WARN", message: "已中止当前任务（已落盘的文件保留，下次拉取将自动校验复用续传）")
    }

    // MARK: - Refresh / Branches / Revisions

    func refreshStatus(workspace: String, alsoFetchRemote: Bool = false, userTriggered: Bool = false) async {
        guard !workspace.isEmpty else { return }
        loadingStatus = true
        defer { loadingStatus = false }
        var args = ["status", "--json", "--branch", selectedBranch, "--bottle", bottleName]
        if !storageRoot.isEmpty {
            args.append(contentsOf: ["--storage-root", storageRoot])
        }
        do {
            let st = try await bridge.runJSON(LauncherStatusResult.self, workspace: workspace, subcommandArgs: args)
            self.status = st
            if self.storageRoot.isEmpty && !st.storage_root.isEmpty {
                self.storageRoot = st.storage_root
            }
            if !st.branch.isEmpty && selectedBranch.isEmpty {
                self.selectedBranch = st.branch
            }
            if alsoFetchRemote && st.config_exists {
                await fetchBranches(workspace: workspace)
                await fetchRevisions(workspace: workspace, notifySuccess: userTriggered)
            }
        } catch {
            showNotice("读取打包版状态失败：\(error.localizedDescription)", isError: true)
        }
    }

    func fetchBranches(workspace: String) async {
        guard !workspace.isEmpty else { return }
        do {
            let res = try await bridge.runJSON(LauncherBranchesResult.self, workspace: workspace, subcommandArgs: ["branches", "--json"])
            self.branches = res.items
            if !res.items.contains(where: { $0.path == selectedBranch }), let first = res.items.first {
                selectedBranch = first.path
            }
        } catch {
            showNotice("读取分支列表失败：\(error.localizedDescription)", isError: true)
        }
    }

    func fetchRevisions(workspace: String, notifySuccess: Bool = false) async {
        guard !workspace.isEmpty else { return }
        loadingRevisions = true
        defer { loadingRevisions = false }
        let prevTop = self.revisions.first?.revision ?? ""
        do {
            let res = try await bridge.runJSON(
                LauncherRevisionsResult.self,
                workspace: workspace,
                subcommandArgs: ["revisions", "--branch", selectedBranch, "--limit", "80", "--json"]
            )
            self.revisions = res.items
            let newTop = res.items.first?.revision ?? res.latest_revision ?? ""
            if selectedRevision.isEmpty
                || !res.items.contains(where: { $0.revision == selectedRevision })
                || (selectedRevision == prevTop && !newTop.isEmpty)
            {
                selectedRevision = newTop
            }
            if notifySuccess {
                let latestText = newTop.isEmpty ? "无记录" : "最新 r\(newTop)"
                showNotice("已刷新版本列表：\(latestText)（共 \(res.items.count) 个版本）", isError: false)
            }
        } catch {
            showNotice("拉取打包版本列表失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Sync / Launch / Kill / Player.log

    func syncBuild(workspace: String, revision: String, fix: Bool) async {
        guard !isRunningTask else {
            showNotice("已有任务正在执行（\(currentTaskTitle)）", isError: true)
            return
        }
        var args = ["sync", "--branch", selectedBranch, "--stream"]
        if !storageRoot.isEmpty { args.append(contentsOf: ["--storage-root", storageRoot]) }
        if !revision.isEmpty { args.append(contentsOf: ["--revision", revision]) }
        if fix { args.append("--fix") }
        let title = fix
            ? "校验并按需修复 \(selectedBranch)"
            : "拉取更新 \(selectedBranch)\(revision.isEmpty ? "（最新）" : " r\(revision)")"
        let ok = await runStreamingTask(workspace: workspace, title: title, args: args)
        if ok {
            await refreshStatus(workspace: workspace, alsoFetchRemote: false)
        }
    }

    func launchGame(workspace: String) async {
        guard !isRunningTask else {
            showNotice("已有任务正在执行（\(currentTaskTitle)）", isError: true)
            return
        }
        var args = [
            "launch",
            "--branch", selectedBranch,
            "--bottle", bottleName,
            "--backend", graphicsBackend,
            enableMSync ? "--msync" : "--no-msync",
            enableMetalFX ? "--metalfx" : "--no-metalfx",
            enableAVX ? "--avx" : "--no-avx",
            "--unity-gfx", unityGfxApi,
            "--window-mode", windowMode,
            "--stream",
        ]
        if !storageRoot.isEmpty { args.append(contentsOf: ["--storage-root", storageRoot]) }
        if enableMetalHud { args.append("--metal-hud") }
        if highResMode { args.append("--high-res") }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let scale = highResMode ? screen.backingScaleFactor : 1.0
            let maxW = max(640, Int(screen.visibleFrame.width * scale))
            let maxH = max(360, Int((screen.visibleFrame.height - 32.0) * scale))
            args.append(contentsOf: ["--max-width", "\(maxW)", "--max-height", "\(maxH)"])
        }
        if !extraArgs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: ["--extra-args", extraArgs.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        let ok = await runStreamingTask(workspace: workspace, title: "通过 CrossOver 启动打包版 (\(graphicsBackend.uppercased()))", args: args)
        if ok {
            try? await Task.sleep(for: .seconds(1.5))
            await refreshStatus(workspace: workspace, alsoFetchRemote: false)
        }
    }

    func purgeBuild(workspace: String) async {
        guard !isRunningTask else {
            showNotice("已有任务正在执行（\(currentTaskTitle)）", isError: true)
            return
        }
        isRunningTask = true
        currentTaskTitle = "清空本地打包目录 \(selectedBranch)"
        appendLog(level: "INFO", message: "▶ 正在清空 \(selectedBranch) 本地打包文件并释放空间…")
        defer {
            isRunningTask = false
            currentTaskTitle = ""
        }
        var args = ["purge", "--branch", selectedBranch, "--json"]
        if !storageRoot.isEmpty { args.append(contentsOf: ["--storage-root", storageRoot]) }
        do {
            let res = try await bridge.runJSON(LauncherSimpleResult.self, workspace: workspace, subcommandArgs: args)
            let msg = res.message ?? "已清空本地打包目录"
            lastSuccess = res.success
            lastMessage = msg
            appendLog(level: res.success ? "OK" : "FAIL", message: msg)
            showNotice(msg, isError: !res.success)
            await refreshStatus(workspace: workspace, alsoFetchRemote: false)
        } catch {
            let msg = "清空失败：\(error.localizedDescription)"
            lastSuccess = false
            lastMessage = msg
            appendLog(level: "FAIL", message: msg)
            showNotice(msg, isError: true)
        }
    }

    func killGame(workspace: String) async {
        do {
            let res = try await bridge.runJSON(LauncherSimpleResult.self, workspace: workspace, subcommandArgs: ["kill", "--json"])
            showNotice(res.message ?? "已终止打包版进程", isError: !res.success)
            appendLog(level: "WARN", message: res.message ?? "已终止打包版进程")
            await refreshStatus(workspace: workspace, alsoFetchRemote: false)
        } catch {
            showNotice("终止失败：\(error.localizedDescription)", isError: true)
        }
    }

    func loadPlayerLog(workspace: String) async {
        do {
            let res = try await bridge.runJSON(
                LauncherPlayerLogResult.self,
                workspace: workspace,
                subcommandArgs: ["player-log", "--bottle", bottleName, "--tail", "150", "--json"]
            )
            self.playerLogPath = res.path
            self.playerLogContent = res.content
        } catch {
            self.playerLogContent = "读取 Player.log 失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Streaming Core

    private func runStreamingTask(workspace: String, title: String, args: [String]) async -> Bool {
        isRunningTask = true
        showLogDrawer = true
        currentTaskTitle = title
        lastSuccess = nil
        lastMessage = nil
        resetProgress()
        progressStage = title
        appendLog(level: "INFO", message: "▶ \(title)")

        let code = await bridge.runStream(workspace: workspace, subcommandArgs: args) { [weak self] line in
            Task { @MainActor [weak self] in
                self?.handleStreamLine(line)
            }
        }

        if isRunningTask {
            isRunningTask = false
            currentTaskTitle = ""
            if lastSuccess == nil {
                lastSuccess = (code == 0)
                if code != 0 {
                    let msg = "任务异常退出（exit=\(code)）"
                    lastMessage = msg
                    appendLog(level: "FAIL", message: msg)
                    showNotice(msg, isError: true)
                }
            }
        }
        return lastSuccess == true
    }

    private func handleStreamLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let env = try? JSONDecoder().decode(LauncherStreamEnvelope.self, from: data) else {
            appendLog(level: "RAW", message: line)
            return
        }
        switch env.event {
        case "log":
            appendLog(level: env.level ?? "INFO", message: env.message ?? "", ts: env.ts)
        case "progress":
            if let st = env.stage, !st.isEmpty { progressStage = st }
            if let frac = env.fraction {
                progressFraction = frac >= 0 ? min(max(frac, 0), 1) : nil
            }
            if let df = env.done_files { progressDoneFiles = df }
            if let tf = env.total_files { progressTotalFiles = tf }
            if let unit = env.item_unit, !unit.isEmpty { progressItemUnit = unit }
            if let db = env.done_bytes { progressDoneBytes = db }
            if let tb = env.total_bytes { progressTotalBytes = tb }
            if let sp = env.speed_mb_s { progressSpeedMBs = sp }
            if let eta = env.eta_sec { progressEtaSec = eta }
            if let cf = env.current_file { progressCurrentFile = cf }
        case "result":
            isRunningTask = false
            currentTaskTitle = ""
            let ok = env.success ?? false
            lastSuccess = ok
            if ok { progressFraction = 1.0 }
            let msg = env.error ?? env.message ?? (ok ? "执行完成" : "执行失败")
            lastMessage = msg
            showNotice(msg, isError: !ok)
        default:
            break
        }
    }

    private static func nowString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}
