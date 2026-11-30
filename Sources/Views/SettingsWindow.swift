import SwiftUI
import AppKit

/// 设置窗口：左侧分组导航 + 右侧内容。
/// 以前是一条 1400px 的长滚动，找"注入"要翻半屏；现在按用途分五组，每组一屏以内。
struct SettingsWindow: View {
    @EnvironmentObject var state: AppState
    @State private var section: SettingsSection = .inject

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Metric.gap) {
                    Text(section.title)
                        .font(.system(size: 18, weight: .semibold))
                    Text(section.caption)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                    content
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear {
            if state.p4Env.user.isEmpty { state.refreshP4() }
            state.refreshInjector()
            state.refreshSnapshotSizes()
            state.refreshUnityTmpSizes()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsSection.allCases) { s in
                Button {
                    section = s
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: s.icon)
                            .font(.system(size: 12))
                            .frame(width: 18)
                        Text(s.title)
                            .font(.system(size: 13))
                        Spacer()
                        if let badge = badge(for: s) {
                            Circle().fill(badge).frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(section == s ? Color.accentColor.opacity(0.15) : .clear)
                    )
                    .foregroundStyle(section == s ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("XYY_Mac_Helper v\(Updater.currentVersion())")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
        }
        .padding(10)
        .frame(width: 180)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    /// 侧边栏小红点：需要你处理的地方
    private func badge(for s: SettingsSection) -> Color? {
        switch s {
        case .inject:
            return state.injectorTargets.contains { $0.status != .inSync } ? .orange : nil
        case .perforce:
            return state.p4Error != nil ? .red : nil
        case .general:
            return state.unityProjectPath.isEmpty || state.unityEditorBinary.isEmpty ? .orange : nil
        case .about:
            if case .available = state.updateStatus { return .blue }
            return nil
        default:
            return nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .general: GeneralSettings()
        case .perforce: PerforceSettings()
        case .inject: InjectSettings()
        case .cleanup: CleanupSettings()
        case .about: AboutSettings()
        }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case inject, general, perforce, cleanup, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "Unity"
        case .perforce: return "Perforce"
        case .inject: return "渲染适配"
        case .cleanup: return "清理"
        case .about: return "关于与更新"
        }
    }

    var icon: String {
        switch self {
        case .general: return "cube"
        case .perforce: return "point.3.connected.trianglepath.dotted"
        case .inject: return "cpu"
        case .cleanup: return "trash"
        case .about: return "info.circle"
        }
    }

    var caption: String {
        switch self {
        case .general: return "工程与 Editor 路径。卡死监控和注入都依赖这里。"
        case .perforce: return "只做 checkout（add / edit），从不提交。注入的文件放进下面选的 CL，防止一次同步就被清掉。"
        case .inject: return "把 Metal 运行时适配脚本写进工程。真源在 App 里，工程里的是副本。"
        case .cleanup: return "监控快照和 Unity 临时文件会越积越多，在这里回收。"
        case .about: return "版本、更新与数据位置。"
        }
    }
}

// MARK: - Unity

struct GeneralSettings: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Card(title: "路径", icon: "folder") {
            PathRow(label: "Unity 工程", path: $state.unityProjectPath, kind: .directory,
                    placeholder: "…/client/unity")
            PathRow(label: "Unity Editor", path: $state.unityEditorBinary, kind: .file,
                    placeholder: "/Applications/Unity/Unity.app/Contents/MacOS/Unity")
            if !state.unityProjectPath.isEmpty && !FileManager.default.fileExists(atPath: state.unityProjectPath + "/Assets") {
                Notice(icon: "exclamationmark.triangle.fill", color: .orange,
                       text: "这个目录下没有 Assets/，看起来不是 Unity 工程根目录。")
            }
        }
    }
}

// MARK: - Perforce

struct PerforceSettings: View {
    @EnvironmentObject var state: AppState
    @State private var showNewCL = false
    @State private var newCLDescription = "[Mac 适配] XYY_Mac_Helper"

    var body: some View {
        Card(title: "连接", icon: "network") {
            MiniButton(icon: "arrow.clockwise", help: "重新读取") { state.refreshP4() }
        } content: {
            PathRow(label: "p4 程序", path: $state.p4Binary, kind: .file, placeholder: "/usr/local/bin/p4")
            field("服务器", text: $state.p4Port, placeholder: "host:1666")
            field("Workspace", text: $state.p4Client, placeholder: "WorkSpace_Ryan_Mac")
            field("用户", text: $state.p4User, placeholder: "留空则读 ~/.p4tickets")
            HStack(spacing: 8) {
                label("密码")
                SecureField("用 ticket 登录可留空", text: $state.p4Password)
                    .font(Theme.mono)
                    .textFieldStyle(.roundedBorder)
            }

            Divider().padding(.vertical, 2)

            if let err = state.p4Error {
                Notice(icon: "xmark.octagon.fill", color: .red, text: err)
            } else {
                HStack(spacing: 6) {
                    StatusDot(on: !state.p4Env.user.isEmpty, size: 8)
                    Text(state.p4Env.user.isEmpty ? "未连接" : "\(state.p4Env.user) @ \(state.p4Env.client)")
                        .font(Theme.mono)
                    if !state.p4Env.serverAddress.isEmpty {
                        Pill(text: state.p4Env.serverAddress)
                    }
                    Spacer()
                }
            }
        }

        Card(title: "注入用的 Changelist", icon: "tray.full") {
            HStack(spacing: 8) {
                Picker("", selection: $state.defaultChangelist) {
                    Text("（未选择）").tag("")
                    ForEach(state.changelists) { cl in
                        Text(cl.label).tag(cl.id)
                    }
                    if !state.defaultChangelist.isEmpty
                        && !state.changelists.contains(where: { $0.id == state.defaultChangelist }) {
                        Text("\(state.defaultChangelist)（手填）").tag(state.defaultChangelist)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 420)
                Button("新建…") { showNewCL = true }
                    .disabled(state.busy.contains(.p4) || state.p4Error != nil)
                Spacer()
            }
            Text("带 ★ 的是描述里含「Mac 适配」的 CL。不选也可以：注入时会自动找一个，没有就新建。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if let err = state.newChangelistError {
                Notice(icon: "xmark.octagon.fill", color: .red, text: err)
            }
        }
        .sheet(isPresented: $showNewCL) { newCLSheet }
    }

    private func label(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: 96, alignment: .leading)
    }

    private func field(_ t: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            label(t)
            TextField(placeholder, text: text)
                .font(Theme.mono)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var newCLSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建 Changelist").font(.system(size: 15, weight: .semibold))
            Text("只创建 pending CL，不会提交。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("描述", text: $newCLDescription)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showNewCL = false }
                Button("创建") {
                    let desc = newCLDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !desc.isEmpty else { return }
                    state.createChangelist(description: desc)
                    showNewCL = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newCLDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - 注入

struct InjectSettings: View {
    @EnvironmentObject var state: AppState

    private var targets: [InjectorTarget] { state.injectorTargets.scriptsWithMetaMerged }
    private var summary: InjectSummary { state.injectSummary }
    private var contentPending: Bool { targets.contains { $0.status == .drift || $0.status == .missing } }
    /// 内容一致但没进 P4，也算"需要处理"：注入的收尾步骤会把它们 add 进 CL
    private var p4Pending: Bool { summary.p4Known && !summary.notInP4.isEmpty }
    private var patchPending: Bool { summary.patchesPending > 0 }
    private var pending: Bool { contentPending || p4Pending || patchPending }

    private var blocker: String? {
        if state.unityProjectPath.isEmpty { return "先在「Unity」里设置工程路径" }
        return nil
    }

    private var busy: Bool { state.busy.contains(.injector) || state.busy.contains(.p4) }

    var body: some View {
        Card(title: "Mac Render Adapt", icon: "cpu", subtitle: "Assets/scripts/Performance/") {
            HStack(spacing: 4) {
                if busy {
                    ProgressView().controlSize(.mini)
                    Text("正在向 P4 核实…").font(.system(size: 10)).foregroundStyle(.tertiary)
                } else if let at = state.injectorCheckedAt {
                    Text("核实于 \(Self.timeFmt.string(from: at))")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                MiniButton(icon: "arrow.clockwise", help: "重新比对文件，并向 P4 核实 CL（后台每 27 秒也会核实一次）") {
                    state.refreshP4()
                    state.refreshInjector(withP4: true)
                }
                .disabled(busy)
            }
        } content: {
            HStack(spacing: 6) {
                InjectStatusPills(summary: summary,
                                  syncedCount: targets.filter { $0.status == .inSync }.count,
                                  total: targets.count)
                Spacer()
            }
            if let err = summary.p4Error {
                Notice(icon: "exclamationmark.triangle.fill", color: .orange,
                       text: "连不上 P4，无法确认文件是否在 CL 里：\(err)")
            }

            VStack(spacing: 0) {
                ForEach(Array(targets.enumerated()), id: \.element.id) { idx, t in
                    HStack(spacing: 8) {
                        Image(systemName: icon(t.status))
                            .font(.system(size: 12))
                            .foregroundStyle(color(t.status))
                            .frame(width: 16)
                        Text(t.basename)
                            .font(Theme.mono)
                        Text(purpose(t.basename))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Pill(text: label(t.status), color: color(t.status))
                        p4Pill(for: t)
                    }
                    .padding(.vertical, 6)
                    if idx < targets.count - 1 { Divider() }
                }
            }

            if !state.filePatchRows.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(state.filePatchRows) { row in
                    HStack(spacing: 8) {
                        Image(systemName: patchIcon(row.status))
                            .font(.system(size: 12))
                            .foregroundStyle(patchColor(row.status))
                            .frame(width: 16)
                        Text(row.patch.basename)
                            .font(Theme.mono)
                        Text("工程脚本补丁")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Pill(text: patchLabel(row.status), color: patchColor(row.status))
                    }
                    .padding(.vertical, 6)
                }
            }

            HStack(spacing: 10) {
                Button {
                    state.applyInnerSafe()
                } label: {
                    Label(buttonTitle, systemImage: pending ? "square.and.arrow.down" : "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!pending || blocker != nil || state.busy.contains(.apply))

                if state.busy.contains(.apply) {
                    ProgressView().controlSize(.small)
                } else if let blocker {
                    Text(blocker).font(.system(size: 11)).foregroundStyle(.orange)
                } else if !pending {
                    Text(summary.p4OK ? "内容一致，且全部在 P4 CL 里" : "内容一致")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if p4Pending && !contentPending {
                    Text("文件在磁盘上，但没进 CL：下次 sync / clean 会被删掉")
                        .font(.system(size: 11)).foregroundStyle(.red)
                }
                Spacer()
            }
            .padding(.top, 4)
        }

        if !state.lastApplyResults.isEmpty {
            Card(title: "上次注入结果", icon: "list.bullet.rectangle") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(state.lastApplyResults) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(r.ok ? Color.green : Color.red)
                            Text(r.basename).font(Theme.mono)
                            Text(r.action)
                                .font(Theme.monoSmall)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }

        Card(title: "注意", icon: "lightbulb") {
            VStack(alignment: .leading, spacing: 4) {
                bullet("Editor 里只跑运行时修复（Metal buffer 兜底、VG 修复），画质档位等只在打包版生效——Editor 改了会被 Unity 写回资产。")
                bullet("脚本和 .meta（固定 GUID）一起写入并 p4 add 进 CL；只 checkout，不提交。CL 状态以 P4 实际查询为准。")
                bullet("注入后需要回到 Unity 等它编译完成。")
            }
        }
    }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    private func bullet(_ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("·").foregroundStyle(.secondary)
            Text(t).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func patchIcon(_ s: FilePatchStatus) -> String {
        switch s {
        case .applied: return "checkmark.circle.fill"
        case .pending, .partial: return "square.and.arrow.down"
        case .conflict: return "exclamationmark.triangle.fill"
        }
    }

    private func patchColor(_ s: FilePatchStatus) -> Color {
        switch s {
        case .applied: return .green
        case .pending, .partial: return .orange
        case .conflict: return .red
        }
    }

    private func patchLabel(_ s: FilePatchStatus) -> String {
        switch s {
        case .applied: return "已打补丁"
        case .pending: return "待打补丁"
        case .partial: return "部分已打"
        case .conflict: return "锚点冲突"
        }
    }

    private var buttonTitle: String {
        if contentPending { return "注入到工程" }
        if p4Pending { return "补加到 CL" }
        if patchPending { return "打工程补丁" }
        return "已是最新"
    }

    /// 某个脚本（连同它的 .meta）在 P4 里的状态
    @ViewBuilder
    private func p4Pill(for t: InjectorTarget) -> some View {
        let states = [state.injectorP4[t.relativePath], state.injectorP4[t.relativePath + ".meta"]].compactMap { $0 }
        if states.isEmpty {
            Pill(text: "P4 ?", color: .secondary)
        } else if states.contains(where: { $0 == .untracked || $0 == .unknown }) {
            Pill(text: "未进 CL", color: .red)
        } else if case .opened(let cl, _)? = states.first {
            Pill(text: cl == "default" ? "default" : "CL \(cl)", color: cl == "default" ? .orange : .secondary)
        } else {
            Pill(text: "depot", color: .secondary)
        }
    }

    private func purpose(_ name: String) -> String {
        switch name {
        case "MacGPUSafeGuard.cs": return "入口"
        case "MacGPUConfig.cs": return "配置"
        case "MacMetalBufferGuard.cs": return "Metal 丢 draw 兜底"
        case "MacQualityProfile.cs": return "画质档位封顶"
        case "MacVgGpuVpFixFeature.cs": return "VG 投影修复"
        default: return ""
        }
    }

    private func icon(_ s: FileStatus) -> String {
        switch s {
        case .inSync: return "checkmark.circle.fill"
        case .drift: return "arrow.triangle.2.circlepath.circle.fill"
        case .missing: return "plus.circle.fill"
        case .templateMissing: return "questionmark.circle.fill"
        }
    }

    private func color(_ s: FileStatus) -> Color {
        switch s {
        case .inSync: return .green
        case .drift: return .orange
        case .missing: return .blue
        case .templateMissing: return .secondary
        }
    }

    private func label(_ s: FileStatus) -> String {
        switch s {
        case .inSync: return "一致"
        case .drift: return "有差异"
        case .missing: return "未注入"
        case .templateMissing: return "缺模板"
        }
    }
}

// MARK: - 清理

struct CleanupSettings: View {
    @EnvironmentObject var state: AppState
    @State private var confirmAll = false
    @State private var confirmTmp = false

    private var snap: SnapshotSizes { state.snapshotSizes }
    private var tmp: UnityTmpSizes { state.unityTmpSizes }

    var body: some View {
        Card(title: "监控快照", icon: "camera.metering.matrix") {
            MiniButton(icon: "folder", help: "在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([AppPaths.supportDir.appendingPathComponent("snapshots")])
            }
            MiniButton(icon: "arrow.clockwise", help: "重新统计") { state.refreshSnapshotSizes() }
        } content: {
            SizeHeadline(bytes: snap.formatted(snap.totalBytes), count: snap.totalCount)
            row("超过 7 天", snap.formatted(snap.olderThan7DaysBytes), snap.olderThan7DaysCount) {
                state.deleteSnapshotsOlderThan7Days()
            }
            row("超过 3 天", snap.formatted(snap.olderThan3DaysBytes), snap.olderThan3DaysCount) {
                state.deleteSnapshotsOlderThan3Days()
            }
            HStack {
                Spacer()
                DangerButton(title: "全部删除", systemImage: "trash", enabled: snap.totalCount > 0) {
                    confirmAll = true
                }
            }
            if !state.lastSnapshotDeleteSummary.isEmpty {
                Notice(icon: "checkmark.circle.fill", color: .green, text: state.lastSnapshotDeleteSummary)
            }
        }
        .confirmationDialog("删除全部监控快照？", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("删除 \(snap.formatted(snap.totalBytes))", role: .destructive) { state.deleteAllSnapshots() }
        } message: {
            Text("快照是卡死时的 Editor.log 与进程采样，删了就没法事后排查。")
        }

        Card(title: "Unity 临时文件", icon: "doc.badge.gearshape") {
            MiniButton(icon: "arrow.clockwise", help: "重新统计") { state.refreshUnityTmpSizes() }
        } content: {
            SizeHeadline(bytes: tmp.formatted(tmp.totalBytes), count: tmp.totalCount)
            Text("进程采样（sample）文件和过大的 Unity 日志。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                DangerButton(title: "清理", systemImage: "trash", enabled: tmp.totalCount > 0) {
                    confirmTmp = true
                }
            }
            if !state.lastUnityTmpDeleteSummary.isEmpty {
                Notice(icon: "checkmark.circle.fill", color: .green, text: state.lastUnityTmpDeleteSummary)
            }
        }
        .confirmationDialog("清理 Unity 临时文件？", isPresented: $confirmTmp, titleVisibility: .visible) {
            Button("清理 \(tmp.formatted(tmp.totalBytes))", role: .destructive) { state.cleanUnityTmpFiles() }
        }
    }

    private func row(_ title: String, _ size: String, _ count: Int, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12)).frame(width: 72, alignment: .leading)
            Text(count == 0 ? "—" : "\(size) · \(count) 项")
                .font(Theme.mono)
                .foregroundStyle(count == 0 ? .secondary : .primary)
            Spacer()
            Button("删除", action: action)
                .controlSize(.small)
                .disabled(count == 0)
        }
    }
}

private struct SizeHeadline: View {
    let bytes: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(count == 0 ? "0" : bytes)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
            Text(count == 0 ? "没有可清理的内容" : "共 \(count) 项")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}

// MARK: - 关于

struct AboutSettings: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Card(title: "更新", icon: "arrow.down.circle") {
            HStack(spacing: 10) {
                AppMark()
                VStack(alignment: .leading, spacing: 2) {
                    Text("XYY_Mac_Helper").font(.system(size: 13, weight: .semibold))
                    Text("v\(Updater.currentVersion())").font(Theme.mono).foregroundStyle(.secondary)
                }
                Spacer()
                updateControl
            }
            if Updater.isAppTranslocated() {
                Notice(icon: "exclamationmark.triangle.fill", color: .orange,
                       text: "App 不在 /Applications 里（被系统隔离运行），无法自动更新。拖进 /Applications 后重开。")
            }
            if case .error(let msg) = state.updateStatus {
                Notice(icon: "exclamationmark.triangle.fill", color: .orange, text: msg)
            }
        }

        Card(title: "数据位置", icon: "externaldrive") {
            KV(key: "数据目录", value: AppPaths.supportDir.path)
            KV(key: "监控脚本", value: AppPaths.watchdogScript.path)
            KV(key: "仓库", value: "github.com/\(Updater.repo)")
            HStack {
                Spacer()
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.supportDir])
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var updateControl: some View {
        switch state.updateStatus {
        case .checking, .downloading, .installing:
            ProgressView().controlSize(.small)
        case .available(let v, let url):
            Button("更新到 v\(v)") { state.downloadAndInstallUpdate(version: v, url: url) }
                .buttonStyle(.borderedProminent)
                .disabled(Updater.isAppTranslocated())
        case .upToDate:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("已是最新").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("重新检查") { state.checkForUpdates() }.controlSize(.small)
            }
        default:
            Button("检查更新") { state.checkForUpdates() }
                .disabled(Updater.isAppTranslocated())
        }
    }
}
