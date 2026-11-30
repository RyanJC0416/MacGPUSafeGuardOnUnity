import SwiftUI
import AppKit

enum PathPickerKind {
    case file, directory
}

/// 表单里的「标签 + 路径输入 + 选择…」行
struct PathRow: View {
    let label: String
    @Binding var path: String
    let kind: PathPickerKind
    var placeholder: String = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            TextField(placeholder, text: $path)
                .font(Theme.mono)
                .textFieldStyle(.roundedBorder)
            Button("选择…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = (kind == .file)
                panel.canChooseDirectories = (kind == .directory)
                panel.allowsMultipleSelection = false
                panel.resolvesAliases = true
                if !path.isEmpty {
                    let base = URL(fileURLWithPath: path)
                    panel.directoryURL = (kind == .directory) ? base : base.deletingLastPathComponent()
                }
                if panel.runModal() == .OK, let url = panel.url {
                    path = url.path
                }
            }
            .controlSize(.small)
        }
    }
}

// MARK: - 主窗口

struct MainWindow: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: Theme.Metric.gap) {
                    HeroStatus()
                    HStack(alignment: .top, spacing: Theme.Metric.gap) {
                        WatchdogCard()
                        UnityProcessCard()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    RenderAdaptCard(openSettings: { openWindow(id: "settings") })
                    LogCard()
                }
                .padding(Theme.Metric.windowPad)
            }
        }
        .frame(minWidth: 760, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            state.refreshWatchdog()
            state.refreshProcessList()
            state.refreshInjector()
            DispatchQueue.main.async {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
    }

    // 顶栏：名字 + 版本 + 更新状态 + 设置
    private var header: some View {
        HStack(spacing: 10) {
            AppMark()
            VStack(alignment: .leading, spacing: 1) {
                Text("XYY_Mac_Helper")
                    .font(.system(size: 15, weight: .semibold))
                Text("逍遥游 · Mac / Metal 编辑器助手")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            UpdateBadge()
            Button {
                openWindow(id: "settings")
            } label: {
                Label("设置", systemImage: "gearshape")
                    .font(.system(size: 12))
            }
            .keyboardShortcut(",", modifiers: .command)
            .focusEffectDisabled()
        }
        .padding(.horizontal, Theme.Metric.windowPad)
        .padding(.vertical, 12)
    }
}

/// 左上角的小标志：圆角方块 + 盾牌
struct AppMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.24, blue: 0.32),
                                              Color(red: 0.10, green: 0.12, blue: 0.17)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 32, height: 32)
    }
}

// MARK: - 总览

/// 一句话告诉你现在安不安全：Watchdog 是否在守、Unity 在不在跑、注入是否一致
struct HeroStatus: View {
    @EnvironmentObject var state: AppState

    private var watchdogOn: Bool { state.watchdogStatus.running }
    private var editorOn: Bool { state.unityProcesses.editorRunning }
    private var injectOK: Bool {
        state.injectSummary.contentOK
            && !patchPending
            && (state.injectSummary.p4OK || state.injectSummary.p4Error != nil || !state.injectSummary.p4Known)
    }
    private var notInP4: Bool { state.injectSummary.p4Known && !state.injectSummary.notInP4.isEmpty }
    private var patchPending: Bool { state.injectSummary.patchesPending > 0 || !state.injectSummary.patchProblems.isEmpty }

    private var level: (icon: String, text: String, color: Color, neutral: Bool) {
        if let evt = state.lastKillEvent, Date().timeIntervalSince(evt.date) < 300 {
            return ("bolt.trianglebadge.exclamationmark.fill", "刚刚拦下一次卡死，Editor 已被结束", .red, false)
        }
        if editorOn && !watchdogOn {
            return ("exclamationmark.shield.fill", "Unity 在运行，但卡死监控没开", .orange, false)
        }
        if notInP4 {
            return ("exclamationmark.triangle.fill", "渲染适配脚本没在 P4 的 CL 里，下次 sync 会被清掉", .red, false)
        }
        if !injectOK {
            return ("arrow.triangle.2.circlepath", "工程里的渲染适配脚本与 App 不一致，需要重新注入", .orange, false)
        }
        if watchdogOn {
            return ("checkmark.shield.fill", editorOn ? "受保护中 · Unity 正在运行" : "受保护中 · 等待 Unity 启动", .green, false)
        }
        return ("shield", "空闲 · Unity 未运行", .secondary, true)
    }

    var body: some View {
        let l = level
        HStack(spacing: 12) {
            Image(systemName: l.icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(l.color)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.text)
                    .font(.system(size: 14, weight: .semibold))
                Text("工程 \(Theme.shortenPath(state.unityProjectPath, keep: 3))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
        .padding(.horizontal, Theme.Metric.cardPad)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Metric.cardRadius, style: .continuous)
                .fill(l.neutral ? Theme.cardBackground : l.color.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metric.cardRadius, style: .continuous)
                .strokeBorder(l.neutral ? Theme.border : l.color.opacity(0.28), lineWidth: 1)
        )
    }
}

// MARK: - Watchdog

struct WatchdogCard: View {
    @EnvironmentObject var state: AppState

    private var running: Bool { state.watchdogStatus.running }

    var body: some View {
        Card(title: "卡死监控", icon: "waveform.path.ecg") {
            Toggle("", isOn: Binding(
                get: { running },
                set: { $0 ? state.activateWatchdog() : state.deactivateWatchdog() }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .tint(.green)
            .disabled(state.busy.contains(.watchdog))
        } content: {
            HStack(spacing: 6) {
                StatusDot(on: running, pulsing: true)
                Text(running ? "运行中" : "未运行")
                    .font(.system(size: 13, weight: .medium))
                if let pid = state.watchdogStatus.pid {
                    Pill(text: "pid \(pid)")
                }
                Spacer()
            }

            Text("Unity 心跳超过 12 秒没更新时，自动抓快照并结束 Editor，避免整机被 GPU 拖死。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let evt = state.lastKillEvent {
                Divider().padding(.vertical, 2)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Date().timeIntervalSince(evt.date) < 300 ? Color.red : Color.orange)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("上次拦截 \(Self.relative(evt.date))")
                            .font(.system(size: 11, weight: .medium))
                        Text(evt.reason)
                            .font(Theme.monoSmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            }

            if state.pathsDriftedFromRunningWatchdog {
                Notice(icon: "exclamationmark.triangle.fill", color: .orange,
                       text: "工程或 Unity 路径已改，正在运行的监控还是旧配置。关掉再开一次即可生效。")
            }
            if !state.watchdogLastError.isEmpty {
                Notice(icon: "xmark.octagon.fill", color: .red, text: state.watchdogLastError)
            }
            Spacer(minLength: 0)
        }
    }

    static func relative(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date))
        if s < 60 { return "\(s) 秒前" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        if s < 86400 { return "\(s / 3600) 小时前" }
        return "\(s / 86400) 天前"
    }
}

// MARK: - Unity 进程

struct UnityProcessCard: View {
    @EnvironmentObject var state: AppState
    @State private var confirmKill: UnityProcess.Kind? = nil

    private var snap: UnityProcessSnapshot { state.unityProcesses }

    var body: some View {
        Card(title: "Unity 进程", icon: "cube.transparent") {
            MiniButton(icon: "arrow.clockwise", help: "刷新") { state.refreshProcessList() }
        } content: {
            processRow(label: "Editor", on: snap.editorRunning, detail: editorDetail, kind: .editor)
            processRow(label: "Hub", on: snap.hubRunning,
                       detail: snap.hubs.first.map { "pid \($0.pid)" } ?? "未运行", kind: .hub)
            HStack(spacing: 6) {
                Image(systemName: "gearshape.2")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(snap.workers.isEmpty ? "无导入进程" : "导入进程 \(snap.workers.count) 个")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.leading, 2)
            Text("结束前会先异步保存诊断快照。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .confirmationDialog(
            confirmKill == .hub ? "结束 Unity Hub？" : "结束 Unity Editor？",
            isPresented: Binding(get: { confirmKill != nil }, set: { if !$0 { confirmKill = nil } }),
            titleVisibility: .visible
        ) {
            Button("结束", role: .destructive) {
                if confirmKill == .hub { state.killUnityHub() } else { state.killUnityEditor() }
                confirmKill = nil
            }
            Button("取消", role: .cancel) { confirmKill = nil }
        } message: {
            Text(confirmKill == .hub ? "Hub 会被强制退出。" : "未保存的场景和资源改动会丢失。会先保存诊断快照。")
        }
    }

    private var editorDetail: String {
        guard let e = snap.editors.first else { return "未运行" }
        let more = snap.editors.count > 1 ? " +\(snap.editors.count - 1)" : ""
        if let name = e.projectName { return "pid \(e.pid)\(more) · \(name)" }
        return "pid \(e.pid)\(more)"
    }

    @ViewBuilder
    private func processRow(label: String, on: Bool, detail: String, kind: UnityProcess.Kind) -> some View {
        HStack(spacing: 8) {
            StatusDot(on: on, size: 8)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 44, alignment: .leading)
            Text(detail)
                .font(Theme.mono)
                .foregroundStyle(on ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            DangerButton(title: "结束", systemImage: "xmark", enabled: on) {
                confirmKill = kind
            }
        }
    }
}

// MARK: - 渲染适配摘要

struct RenderAdaptCard: View {
    @EnvironmentObject var state: AppState
    var openSettings: () -> Void

    private var targets: [InjectorTarget] { state.injectorTargets.scriptsWithMetaMerged }
    private var synced: Int { targets.filter { $0.status == .inSync }.count }
    private var allSynced: Bool { synced == targets.count && !targets.isEmpty }

    var body: some View {
        Card(title: "Mac 渲染适配", icon: "cpu", subtitle: "运行时注入 · \(targets.count) 个脚本") {
            Button(state.injectSummary.allOK ? "管理…" : "去处理…", action: openSettings)
                .controlSize(.small)
        } content: {
            HStack(spacing: 6) {
                InjectStatusPills(summary: state.injectSummary, syncedCount: synced, total: targets.count)
                Spacer()
            }
            FeatureGrid()
        }
    }
}

/// 这版适配实际做了什么——一眼看到"保了什么、丢了什么"
struct FeatureGrid: View {
    private let items: [(String, String, Color)] = [
        ("checkmark.circle.fill", "Metal 丢 draw 兜底（体素探针 / 草 / VG）", .green),
        ("checkmark.circle.fill", "云 / 雾 / 反射 / AO / TAA 按档降参保留", .green),
        ("checkmark.circle.fill", "帧率与 VSync 控制，防 GPU 超时", .green),
        ("minus.circle.fill", "SSGI 关闭；GPU 粒子 / 粒子云丢弃", .orange),
        ("info.circle.fill", "Editor 内只做运行时修复，不改资产", .blue),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                            GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                HStack(spacing: 6) {
                    Image(systemName: it.0)
                        .font(.system(size: 11))
                        .foregroundStyle(it.2)
                    Text(it.1)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
            }
        }
    }
}

// MARK: - 日志

struct LogCard: View {
    @EnvironmentObject var state: AppState

    /// 合并续行：manual kill 会把多个 pid 打在后续行里（纯数字），并回上一条
    private var lines: [String] {
        var out: [String] = []
        for raw in state.watchdogLogTail.split(separator: "\n", omittingEmptySubsequences: true) {
            let l = String(raw).trimmingCharacters(in: .whitespaces)
            if !l.hasPrefix("["), !out.isEmpty, l.allSatisfy({ $0.isNumber || $0 == " " || $0 == "," }) {
                out[out.count - 1] += ", " + l
            } else if l.contains("Operation not permitted") {
                continue   // 老版本 watchdog 调 /bin/ps 被拒的噪音，新版已不用 ps
            } else {
                out.append(l)
            }
        }
        return out
    }

    var body: some View {
        Card(title: "监控日志", icon: "text.alignleft",
             subtitle: lines.isEmpty ? nil : "最近 \(lines.count) 行") {
            HStack(spacing: 2) {
                MiniButton(icon: "doc.on.doc", help: "复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.watchdogLogTail, forType: .string)
                }
                MiniButton(icon: "folder", help: "在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.watchdogLog])
                }
                MiniButton(icon: "arrow.clockwise", help: "刷新") { state.refreshWatchdog() }
            }
        } content: {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if lines.isEmpty {
                            Text("（暂无日志）")
                                .font(Theme.mono)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                            LogLine(line: line).id(idx)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 200)
                .background(Theme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Metric.innerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Metric.innerRadius, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
                .onChange(of: lines.count) {
                    if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
                .onChange(of: state.watchdogLogTail.isEmpty) {
                    if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        }
    }
}

/// 一行日志：时间戳淡显，kill 标红，启停用强调色
struct LogLine: View {
    let line: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let (ts, msg) = parts {
                Text(ts)
                    .font(Theme.monoSmall)
                    .foregroundStyle(.tertiary)
                Text(msg)
                    .font(Theme.mono)
                    .foregroundStyle(color(for: msg))
            } else {
                Text(line)
                    .font(Theme.mono)
                    .foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var parts: (String, String)? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let ts = String(line[line.index(after: line.startIndex)..<close])
        // 只保留 "MM-dd HH:mm:ss"，年份占地方
        let short = ts.count >= 19 ? String(ts.dropFirst(5)) : ts
        let msg = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return (short, msg)
    }

    private func color(for msg: String) -> Color {
        let m = msg.lowercased()
        if m.contains("skip") || m.contains("edit mode") { return .secondary }   // 正常的"跳过"不该吵
        if m.contains("freeze") || m.contains("frozen") { return .red }
        if m.contains("kill") { return .red }
        if m.contains("error") || m.contains("warn") { return .orange }
        if m.contains("started") || m.contains("stopped") { return .accentColor }
        return .primary
    }
}

// MARK: - 提示条

struct Notice: View {
    let icon: String
    let color: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.opacity(0.10)))
    }
}

// MARK: - 更新徽标

struct UpdateBadge: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 6) {
            switch state.updateStatus {
            case .checking:
                ProgressView().controlSize(.mini)
                Text("检查更新…").font(.system(size: 11)).foregroundStyle(.secondary)
            case .available(let version, let url):
                Button {
                    state.downloadAndInstallUpdate(version: version, url: url)
                } label: {
                    Label("更新到 v\(version)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(Updater.isAppTranslocated())
            case .downloading:
                ProgressView().controlSize(.mini)
                Text("下载中…").font(.system(size: 11)).foregroundStyle(.secondary)
            case .installing:
                ProgressView().controlSize(.mini)
                Text("安装中…").font(.system(size: 11)).foregroundStyle(.secondary)
            case .error(let msg):
                Button { state.checkForUpdates() } label: {
                    Label("更新检查失败", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.borderless)
                .help("\(msg)\n点击重试")
            default:
                Button { state.checkForUpdates() } label: {
                    Text("v\(Updater.currentVersion())")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(state.updateStatus == .upToDate ? "已是最新 · 点击重新检查" : "点击检查更新")
            }
        }
    }
}
