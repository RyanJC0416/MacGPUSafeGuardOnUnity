import Foundation
import SwiftUI

enum BusyKind: String, Hashable, Sendable {
    case watchdog, p4
    case injector, apply
    case sceneGuardInjector, sceneGuardApply
    case sceneGuardToolsInjector, sceneGuardToolsApply
    case patches
}

@MainActor
final class AppState: ObservableObject {
    @Published var p4Binary: String { didSet { UserDefaults.standard.set(p4Binary, forKey: DefaultsKey.p4Binary) } }
    @Published var p4Port: String { didSet { UserDefaults.standard.set(p4Port, forKey: DefaultsKey.p4Port) } }
    @Published var p4Client: String { didSet { UserDefaults.standard.set(p4Client, forKey: DefaultsKey.p4Client) } }
    @Published var p4User: String { didSet { UserDefaults.standard.set(p4User, forKey: DefaultsKey.p4User) } }
    @Published var unityProjectPath: String { didSet { UserDefaults.standard.set(unityProjectPath, forKey: DefaultsKey.unityProjectPath) } }
    @Published var unityEditorBinary: String { didSet { UserDefaults.standard.set(unityEditorBinary, forKey: DefaultsKey.unityEditorBinary) } }
    @Published var defaultChangelist: String { didSet { UserDefaults.standard.set(defaultChangelist, forKey: DefaultsKey.defaultChangelist) } }
    @Published var p4Password: String { didSet { UserDefaults.standard.set(p4Password, forKey: DefaultsKey.p4Password) } }

    @Published var watchdogStatus: WatchdogStatus = WatchdogStatus(running: false, pid: nil, raw: "(unknown)")
    @Published var watchdogLogTail: String = ""
    @Published var watchdogLastError: String = ""
    @Published var lastKillEvent: KillEvent? = nil
    @Published var watchdogRunningConfig: WatchdogConfig? = nil

    @Published var p4Env: P4Env = P4Env()
    @Published var p4Error: String? = nil
    @Published var changelists: [P4Changelist] = []
    @Published var newChangelistError: String? = nil

    @Published var injectorTargets: [InjectorTarget] = UnityInjector.innerSafeSpecs
    @Published var sceneGuardTargets: [InjectorTarget] = UnityInjector.sceneGuardSpecs
    @Published var sceneGuardToolsTargets: [InjectorTarget] = UnityInjector.sceneGuardToolsSpecs
    @Published var patchTargets: [PatchRow] = []
    @Published var lastApplyResults: [InjectorResult] = []
    @Published var lastSceneGuardApplyResults: [InjectorResult] = []
    @Published var lastSceneGuardToolsApplyResults: [InjectorResult] = []
    @Published var lastPatchApplyResults: [InjectorResult] = []
    @Published var processList: String = ""
    @Published var updateStatus: UpdateStatus = .idle
    /// 启动时静默检查失败的原因（不弹红字，仅用于排查/日志）
    @Published var lastSilentUpdateError: String = ""
    @Published var snapshotSizes: SnapshotSizes = SnapshotSizes()
    @Published var lastSnapshotDeleteSummary: String = ""
    @Published var unityTmpSizes: UnityTmpSizes = UnityTmpSizes()
    @Published var lastUnityTmpDeleteSummary: String = ""

    @Published private(set) var busy: Set<BusyKind> = []

    private var refreshTimer: Timer?

    var pathsDriftedFromRunningWatchdog: Bool {
        guard watchdogStatus.running, let cfg = watchdogRunningConfig else { return false }
        return cfg.project != unityProjectPath || cfg.editor != unityEditorBinary
    }

    var iconState: WatchdogIconState {
        if let evt = lastKillEvent, Date().timeIntervalSince(evt.date) < 60 {
            return .recentKill
        }
        return watchdogStatus.running ? .on : .off
    }

    init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            DefaultsKey.p4Binary: "",
            DefaultsKey.p4Port: "",
            DefaultsKey.p4Client: "",
            DefaultsKey.p4User: "",
            DefaultsKey.unityProjectPath: "",
            DefaultsKey.unityEditorBinary: "",
            DefaultsKey.defaultChangelist: "",
            DefaultsKey.p4Password: "",
        ])
        self.p4Binary = d.string(forKey: DefaultsKey.p4Binary) ?? ""
        self.p4Port = d.string(forKey: DefaultsKey.p4Port) ?? ""
        self.p4Client = d.string(forKey: DefaultsKey.p4Client) ?? ""
        self.p4User = d.string(forKey: DefaultsKey.p4User) ?? ""
        self.unityProjectPath = d.string(forKey: DefaultsKey.unityProjectPath) ?? ""
        self.unityEditorBinary = d.string(forKey: DefaultsKey.unityEditorBinary) ?? ""
        self.defaultChangelist = d.string(forKey: DefaultsKey.defaultChangelist) ?? ""
        self.p4Password = d.string(forKey: DefaultsKey.p4Password) ?? ""
        startBackgroundRefresh()
        // 启动时静默检查：失败不打扰（上次是 Keychain 里过期的 token 导致一开窗就挂红字）
        checkForUpdates(interactive: false)
        refreshSnapshotSizes()
    }

    func makeP4() -> P4Manager {
        P4Manager(p4Binary: p4Binary, p4Port: p4Port, p4Client: p4Client, p4User: p4User, p4Password: p4Password, cwd: unityProjectPath.isEmpty ? nil : unityProjectPath)
    }

    func makeInjector(channel: InjectorChannel = .innerSafe) -> UnityInjector {
        UnityInjector(channel: channel, unityProjectPath: unityProjectPath, p4: makeP4())
    }


    /// 补丁状态汇总（detached 任务里用；只做纯计算，不碰 UI 状态）。
    private nonisolated static func collectPatchRows(_ inj: PatchInjector) -> [PatchRow] {
        inj.loadSpecs().map { spec in
            let text: String
            switch inj.status(of: spec) {
            case .applied: text = "applied"
            case .notApplied: text = "not applied"
            case .targetMissing: text = "target missing"
            case .anchorMissing: text = "anchor missing (需更新补丁)"
            case .payloadMissing: text = "payload missing"
            }
            return PatchRow(id: spec.id, target: spec.target, note: spec.note ?? "", statusText: text)
        }
    }

    func makePatchInjector() -> PatchInjector? {
        guard let base = Bundle.main.resourceURL else { return nil }
        return PatchInjector(
            unityProjectPath: unityProjectPath,
            p4: makeP4(),
            patchBundleURL: base.appendingPathComponent("patches", isDirectory: true)
        )
    }

    /// 工程自有文件的补丁通道：只 checkout（p4 edit），永不 submit / add。
    func refreshPatches() {
        guard !busy.contains(.patches) else { return }
        busy.insert(.patches)
        guard let inj = makePatchInjector() else {
            busy.remove(.patches)
            patchTargets = []
            return
        }
        Task.detached(priority: .userInitiated) {
            let rows = AppState.collectPatchRows(inj)
            await MainActor.run {
                self.patchTargets = rows
                self.busy.remove(.patches)
            }
        }
    }

    func applyPatches() {
        guard !busy.contains(.patches) else { return }
        busy.insert(.patches)
        guard let inj = makePatchInjector() else {
            busy.remove(.patches)
            return
        }
        let cl = defaultChangelist
        Task.detached(priority: .userInitiated) {
            let out = inj.applyAll(changelist: cl)
            let results = out.map { InjectorResult(basename: $0.id, action: $0.action, ok: $0.ok) }
            let rows = AppState.collectPatchRows(inj)
            await MainActor.run {
                self.lastPatchApplyResults = results
                self.patchTargets = rows
                self.busy.remove(.patches)
            }
        }
    }

    func revertPatches() {
        guard !busy.contains(.patches) else { return }
        busy.insert(.patches)
        guard let inj = makePatchInjector() else {
            busy.remove(.patches)
            return
        }
        Task.detached(priority: .userInitiated) {
            let out = inj.revertAll()
            let results = out.map { InjectorResult(basename: $0.id, action: $0.action, ok: $0.ok) }
            await MainActor.run {
                self.lastPatchApplyResults = results
                self.busy.remove(.patches)
            }
        }
    }

    func activateWatchdog() {
        guard !busy.contains(.watchdog) else { return }
        watchdogLastError = ""
        guard !unityProjectPath.isEmpty, !unityEditorBinary.isEmpty else {
            watchdogLastError = "Unity project path or Unity editor binary not set"
            return
        }
        if !p4Port.isEmpty || !p4Client.isEmpty {
            let p4 = makeP4()
            let (_, p4Err) = p4.readEnv()
            if let p4Err {
                watchdogLastError = "P4 connection check failed: \(p4Err)"
                return
            }
        }
        busy.insert(.watchdog)
        let projectPath = unityProjectPath
        let editorBin = unityEditorBinary
        Task.detached(priority: .userInitiated) {
            // pre-check: don't re-render if already running, so on-disk script keeps reflecting the live process config
            let pre = Watchdog.status()
            let renderErr: String? = pre.running ? nil : {
                do {
                    try Watchdog.renderScript(unityProjectPath: projectPath, unityEditorBinary: editorBin)
                    return nil
                } catch {
                    return "render script failed: \(error.localizedDescription)"
                }
            }()
            let startErr: String? = {
                guard renderErr == nil else { return nil }
                let r = Watchdog.start()
                if !r.ok && !r.stdout.contains("already running") {
                    return "start failed: \((r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines))"
                }
                return nil
            }()
            let status = Watchdog.status()
            let logTail = Watchdog.tailLog(lines: 80)
            let lastKill = Watchdog.parseLastKillEvent(from: logTail)
            let runningCfg = Watchdog.currentRunningConfig()
            await MainActor.run {
                if let renderErr {
                    self.watchdogLastError = renderErr
                } else if let startErr {
                    self.watchdogLastError = startErr
                }
                self.watchdogStatus = status
                self.watchdogLogTail = logTail
                self.lastKillEvent = lastKill
                self.watchdogRunningConfig = runningCfg
                self.busy.remove(.watchdog)
            }
        }
    }

    func deactivateWatchdog() {
        guard !busy.contains(.watchdog) else { return }
        watchdogLastError = ""
        busy.insert(.watchdog)
        Task.detached(priority: .userInitiated) {
            let r = Watchdog.stop()
            let stopErr: String? = r.ok ? nil :
                "stop failed: \((r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines))"
            let status = Watchdog.status()
            let logTail = Watchdog.tailLog(lines: 80)
            let lastKill = Watchdog.parseLastKillEvent(from: logTail)
            let runningCfg = Watchdog.currentRunningConfig()
            await MainActor.run {
                if let stopErr {
                    self.watchdogLastError = stopErr
                }
                self.watchdogStatus = status
                self.watchdogLogTail = logTail
                self.lastKillEvent = lastKill
                self.watchdogRunningConfig = runningCfg
                self.busy.remove(.watchdog)
            }
        }
    }

    func refreshWatchdog() {
        guard !busy.contains(.watchdog) else { return }
        busy.insert(.watchdog)
        Task.detached(priority: .userInitiated) {
            let s = Watchdog.status()
            let t = Watchdog.tailLog(lines: 80)
            let lastKill = Watchdog.parseLastKillEvent(from: t)
            let runningCfg = Watchdog.currentRunningConfig()
            await MainActor.run {
                self.watchdogStatus = s
                self.watchdogLogTail = t
                self.lastKillEvent = lastKill
                self.watchdogRunningConfig = runningCfg
                self.busy.remove(.watchdog)
            }
        }
    }

    func killUnityEditor() {
        Task.detached(priority: .userInitiated) {
            _ = KillTool.killEditor()
        }
    }

    func killUnityHub() {
        Task.detached(priority: .userInitiated) {
            _ = KillTool.killHub()
            await MainActor.run {
                self.refreshProcessList()
            }
        }
    }

    func refreshProcessList() {
        Task.detached(priority: .userInitiated) {
            let r = KillTool.list()
            let output = r.stdout.isEmpty ? (r.stderr.isEmpty ? "(no output)" : r.stderr) : r.stdout
            await MainActor.run {
                self.processList = output
            }
        }
    }

    func createChangelist(description: String, selectAfterCreate: Bool = true) {
        guard !busy.contains(.p4) else { return }
        busy.insert(.p4)
        newChangelistError = nil
        let p4 = makeP4()
        Task.detached(priority: .userInitiated) {
            let (newId, createErr) = p4.createChangelist(description: description)
            if let createErr {
                await MainActor.run {
                    self.newChangelistError = createErr
                    self.busy.remove(.p4)
                }
                return
            }
            let (envR, envErr) = p4.readEnv()
            let cls: [P4Changelist]
            let listErr: String?
            if envErr == nil {
                let (list, err) = p4.listPendingChangelists(env: envR)
                cls = list
                listErr = err
            } else {
                cls = []
                listErr = envErr
            }
            await MainActor.run {
                self.p4Env = envR
                self.p4Error = listErr
                self.changelists = cls
                if selectAfterCreate, let newId {
                    self.defaultChangelist = newId
                }
                self.newChangelistError = nil
                self.busy.remove(.p4)
            }
        }
    }

    func refreshP4() {
        guard !busy.contains(.p4) else { return }
        busy.insert(.p4)
        let p4 = makeP4()
        Task.detached(priority: .userInitiated) {
            let (envR, envErr) = p4.readEnv()
            let cls: [P4Changelist]
            let finalErr: String?
            if envErr == nil {
                let (list, listErr) = p4.listPendingChangelists(env: envR)
                cls = list
                finalErr = listErr
            } else {
                cls = []
                finalErr = envErr
            }
            await MainActor.run {
                self.p4Env = envR
                self.p4Error = finalErr
                self.changelists = cls
                self.busy.remove(.p4)
            }
        }
    }

    func refreshInjector() {
        guard !busy.contains(.injector) else { return }
        busy.insert(.injector)
        let inj = makeInjector(channel: .innerSafe)
        Task.detached(priority: .userInitiated) {
            let targets = inj.check()
            await MainActor.run {
                self.injectorTargets = targets
                self.busy.remove(.injector)
            }
        }
    }

    func refreshSceneGuard() {
        guard !busy.contains(.sceneGuardInjector) else { return }
        busy.insert(.sceneGuardInjector)
        let inj = makeInjector(channel: .sceneGuard)
        Task.detached(priority: .userInitiated) {
            let targets = inj.check()
            await MainActor.run {
                self.sceneGuardTargets = targets
                self.busy.remove(.sceneGuardInjector)
            }
        }
    }

    func refreshSceneGuardTools() {
        guard !busy.contains(.sceneGuardToolsInjector) else { return }
        busy.insert(.sceneGuardToolsInjector)
        let inj = makeInjector(channel: .sceneGuardTools)
        Task.detached(priority: .userInitiated) {
            let targets = inj.check()
            await MainActor.run {
                self.sceneGuardToolsTargets = targets
                self.busy.remove(.sceneGuardToolsInjector)
            }
        }
    }

    func applyInnerSafe() {
        guard !busy.contains(.apply) else { return }
        busy.insert(.apply)
        let inj = makeInjector(channel: .innerSafe)
        let cl = defaultChangelist
        Task.detached(priority: .userInitiated) {
            let results = inj.apply(changelist: cl)
            let targets = inj.check()
            await MainActor.run {
                self.lastApplyResults = results
                self.injectorTargets = targets
                self.busy.remove(.apply)
            }
        }
    }

    func applySceneGuard() {
        guard !busy.contains(.sceneGuardApply) else { return }
        busy.insert(.sceneGuardApply)
        let inj = makeInjector(channel: .sceneGuard)
        let cl = defaultChangelist
        Task.detached(priority: .userInitiated) {
            let results = inj.apply(changelist: cl)
            let targets = inj.check()
            await MainActor.run {
                self.lastSceneGuardApplyResults = results
                self.sceneGuardTargets = targets
                self.busy.remove(.sceneGuardApply)
            }
        }
    }

    func applySceneGuardTools() {
        guard !busy.contains(.sceneGuardToolsApply) else { return }
        busy.insert(.sceneGuardToolsApply)
        let inj = makeInjector(channel: .sceneGuardTools)
        let cl = defaultChangelist
        Task.detached(priority: .userInitiated) {
            let results = inj.apply(changelist: cl)
            let targets = inj.check()
            await MainActor.run {
                self.lastSceneGuardToolsApplyResults = results
                self.sceneGuardToolsTargets = targets
                self.busy.remove(.sceneGuardToolsApply)
            }
        }
    }

    /// - Parameter interactive: 用户主动点的才把失败显示成错误；
    ///   启动时的后台检查失败就安静地回到 idle，别让人以为 App 坏了。
    func checkForUpdates(interactive: Bool = true) {
        guard updateStatus != .checking && updateStatus != .downloading(progress: "") && updateStatus != .installing else { return }
        updateStatus = .checking
        Task.detached(priority: .background) {
            let result = await Updater.check()
            await MainActor.run {
                if let err = result.error {
                    self.updateStatus = interactive ? .error(err) : .idle
                    if !interactive { self.lastSilentUpdateError = err }
                } else if result.hasUpdate, let url = result.downloadURL, !url.isEmpty {
                    self.updateStatus = .available(version: result.latestVersion, url: url)
                } else if result.hasUpdate {
                    self.updateStatus = .error("Update \(result.latestVersion) found but download URL is missing")
                } else {
                    self.updateStatus = .upToDate
                }
            }
        }
    }

    func downloadAndInstallUpdate(version: String, url: String) {
        guard updateStatus != .downloading(progress: "") && updateStatus != .installing else { return }
        updateStatus = .downloading(progress: "0%")
        Task.detached(priority: .userInitiated) {
            let err = await Updater.download(version: version, url: url)
            await MainActor.run {
                if let err = err {
                    self.updateStatus = .error(err)
                    return
                }
                self.updateStatus = .downloaded(version: version)
                let installErr = Updater.install(version: version)
                if let installErr = installErr {
                    self.updateStatus = .error(installErr)
                } else {
                    self.updateStatus = .installing
                    NSApplication.shared.terminate(nil)
                }
            }
        }
    }

    func refreshSnapshotSizes() {
        Task.detached(priority: .userInitiated) {
            let sizes = SnapshotManager.computeSizes()
            await MainActor.run {
                self.snapshotSizes = sizes
            }
        }
    }

    func deleteAllSnapshots() {
        runDelete { SnapshotManager.deleteAll() }
    }

    func deleteSnapshotsOlderThan7Days() {
        runDelete { SnapshotManager.deleteOlderThan(days: 7) }
    }

    func deleteSnapshotsOlderThan3Days() {
        runDelete { SnapshotManager.deleteOlderThan(days: 3) }
    }

    func refreshUnityTmpSizes() {
        Task.detached(priority: .userInitiated) {
            let sizes = UnityTmpCleaner.computeSizes()
            await MainActor.run {
                self.unityTmpSizes = sizes
            }
        }
    }

    func cleanUnityTmpFiles() {
        Task.detached(priority: .userInitiated) {
            let result = UnityTmpCleaner.clean()
            let sizes = UnityTmpCleaner.computeSizes()
            await MainActor.run {
                let mb = Double(result.freedBytes) / 1024 / 1024
                if let err = result.error {
                    self.lastUnityTmpDeleteSummary = "Deleted \(result.deletedCount) files (\(String(format: "%.1f", mb)) MB); last error: \(err)"
                } else {
                    self.lastUnityTmpDeleteSummary = "Deleted \(result.deletedCount) files, freed \(String(format: "%.1f", mb)) MB"
                }
                self.unityTmpSizes = sizes
            }
        }
    }

    private func runDelete(_ op: @escaping () -> SnapshotDeleteResult) {
        Task.detached(priority: .userInitiated) {
            let result = op()
            let sizes = SnapshotManager.computeSizes()
            await MainActor.run {
                let mb = Double(result.freedBytes) / 1024 / 1024
                if let err = result.error {
                    self.lastSnapshotDeleteSummary = "Deleted \(result.deletedCount) files (\(String(format: "%.1f", mb)) MB); last error: \(err)"
                } else {
                    self.lastSnapshotDeleteSummary = "Deleted \(result.deletedCount) files, freed \(String(format: "%.1f", mb)) MB"
                }
                self.snapshotSizes = sizes
            }
        }
    }

    func startBackgroundRefresh() {
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshWatchdog() }
        }
    }

    func stopBackgroundRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
