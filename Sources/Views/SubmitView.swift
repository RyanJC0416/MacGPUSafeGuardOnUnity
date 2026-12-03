import SwiftUI
import AppKit

private enum SubmitTabMode: String, CaseIterable, Identifiable, Hashable {
    case submit = "提交 CL"
    case reconcile = "对比入库"
    case sync = "同步更新"
    var id: String { rawValue }
}

struct SubmitView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var tab: SubmitTabMode = .submit

    @State private var info: SubmitInfoResult? = nil
    @State private var loadingInfo: Bool = false
    @State private var cls: [SubmitCLSummary] = []
    @State private var detail: SubmitCLDetail? = nil
    @State private var loadingDetail: Bool = false

    @State private var selectedFiles: Set<String> = []
    @State private var multiCLInput: String = ""
    @State private var skipCheck: Bool = false
    @State private var showLogPane: Bool = true

    private var selectedCLBinding: Binding<String> { $state.submitSelectedCL }
    private var selectedCL: String {
        get { state.submitSelectedCL }
        nonmutating set { state.submitSelectedCL = newValue }
    }
    private var descDraftBinding: Binding<String> { $state.submitDescDraft }
    private var descDraft: String {
        get { state.submitDescDraft }
        nonmutating set { state.submitDescDraft = newValue }
    }

    // 新建 CL 弹窗状态
    @State private var showNewCLSheet: Bool = false
    @State private var newCLDesc: String = ""
    @State private var showRevertConfirm: Bool = false
    @State private var showDeleteCLConfirm: Bool = false
    @State private var showSubmitConfirm: Bool = false
    @State private var showTapdPicker: Bool = false

    // 对比入库
    @State private var selectedPreset: String = ""
    @State private var reconcileItems: [SubmitReconcileItem] = []
    @State private var selectedReconcilePaths: Set<String> = []
    @State private var scanningReconcile: Bool = false
    @State private var reconcileTargetCL: String = "new"
    @State private var reconcileNewDesc: String = "[config] 更新配置与资源"

    // 同步更新
    @State private var syncForce: Bool = false

    // P4 环境切换
    @State private var activeEnvName: String = ""
    @State private var activePort: String = ""
    @State private var activeCheckServer: String = ""
    @State private var bannerError: String? = nil

    private var workspaceRoot: String {
        state.resolvedWorkspaceRoot()
    }

    private var activeClientOverride: String? {
        state.p4Client.isEmpty ? nil : state.p4Client
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider()
            VSplitView {
                VStack(spacing: 0) {
                    if let err = bannerError, !err.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.red)
                            Text(err)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.red)
                                .lineLimit(2)
                            Spacer()
                            Button("关闭") { bannerError = nil }
                                .controlSize(.mini)
                        }
                        .padding(.horizontal, Theme.Metric.windowPad)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.08))
                        Divider()
                    }

                    Group {
                        switch tab {
                        case .submit: submitTabBody
                        case .reconcile: reconcileTabBody
                        case .sync: syncTabBody
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minHeight: 280, maxHeight: .infinity)

                if showLogPane {
                    SubmitLogPane(store: state.submitLogStore) {
                        state.submitBridge.cancelActiveTask()
                    }
                    .frame(minHeight: 140, idealHeight: 205, maxHeight: .infinity)
                }
            }
        }
        .background(Theme.canvasBackground)
        .onAppear {
            if info == nil && !loadingInfo {
                refreshAll()
            }
        }
        .sheet(isPresented: $showNewCLSheet) {
            newCLModal
        }
        .alert("确认回退选中文件？", isPresented: $showRevertConfirm) {
            Button("备份并回退", role: .destructive) { revertSelectedFiles() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将先自动备份至 AppSupport（iron rule #7），随后撤销选中 \(selectedFiles.count) 个文件的本地修改。")
        }
        .alert("确认删除空 CL \(selectedCL)？", isPresented: $showDeleteCLConfirm) {
            Button("删除 CL", role: .destructive) { deleteCurrentCL() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("若该 CL 存在 shelve 将一并清理并删除 Changelist #\(selectedCL)。")
        }
        .alert("确认检查并提交 CL \(selectedCL)？", isPresented: $showSubmitConfirm) {
            Button("确认开始", role: .none) { startSubmitFlow(mode: "submit") }
            Button("取消", role: .cancel) {}
        } message: {
            Text(skipCheck
                 ? "已勾选跳过 CheckServer：将直接备份、清理搁置并提交至 Perforce。"
                 : "将自动锁定描述（附 [Submit By SubmitTool]）、刷新 Shelve、过 CheckServer 与一致性守卫校验后自动提交。")
        }
    }

    // MARK: - 顶栏（统一 HIGPageHeader）

    private var topHeaderBar: some View {
        HIGPageHeader(
            title: "提交工具",
            subtitle: info.map { "\($0.p4user) @ \($0.p4client)" } ?? "原生 P4 CLI · CheckServer 预检 · 一致性守卫",
            icon: "paperplane.fill",
            iconColor: .blue
        ) {
            HStack(spacing: 8) {
                HIGSegmentBar(
                    items: SubmitTabMode.allCases,
                    selection: $tab,
                    title: { $0.rawValue }
                )

                if let inf = info {
                    HStack(spacing: 5) {
                        StatusDot(on: inf.check_server_ok, size: 6)
                        Text(inf.check_server_ok ? "就绪 · 队列 \(inf.queue_total)" : "离线")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(inf.check_server_ok ? Color.green : Color.red)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.wellBackground))
                    .fixedSize()
                    .help(inf.check_server_ok ? "CheckServer 就绪（队列 \(inf.queue_total)）" : "CheckServer 离线")

                    if !inf.env_presets.isEmpty {
                        Picker("", selection: $activeEnvName) {
                            ForEach(inf.env_presets) { env in
                                Text(env.name).tag(env.name)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 78)
                        .controlSize(.small)
                        .onChange(of: activeEnvName) { _, newName in
                            if let match = inf.env_presets.first(where: { $0.name == newName }) {
                                activePort = match.p4port
                                activeCheckServer = match.check_server_url
                                refreshAll()
                            }
                        }
                    }
                }

                Button {
                    newCLDesc = ""
                    showNewCLSheet = true
                } label: {
                    Label("新建 CL", systemImage: "plus")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(state.submitLogStore.isRunning)

                Button {
                    refreshAll()
                } label: {
                    if loadingInfo || loadingDetail {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .help("刷新 Pending CL 与服务端状态")
                .disabled(loadingInfo || state.submitLogStore.isRunning)
            }
        }
    }

    // MARK: - Tab 1: 提交 CL

    private var submitTabBody: some View {
        HSplitView {
            // 左侧 CL 列表
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Pending CL (\(cls.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)

                Divider()

                List(cls, selection: selectedCLBinding) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(item.cl == "default" ? "default" : "CL \(item.cl)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            Spacer()
                            Text("\(item.opened_count) 文件")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            if item.shelved_count > 0 {
                                Text("S:\(item.shelved_count)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Color.blue)
                                    .padding(.horizontal, 4)
                                    .background(Capsule().fill(Color.blue.opacity(0.12)))
                            }
                            if item.stale_count > 0 {
                                Text("旧:\(item.stale_count)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Color.orange)
                                    .padding(.horizontal, 4)
                                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                            }
                        }
                        Text(item.shortDesc)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 3)
                    .tag(item.cl)
                }
                .listStyle(.sidebar)
                .onChange(of: selectedCL) { _, newCL in
                    if !newCL.isEmpty {
                        loadCLDetail(newCL)
                    }
                }
            }
            .frame(minWidth: 230, idealWidth: 260, maxWidth: 310)

            // 右侧详情与提交面板
            if let det = detail {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            descriptionEditorSection(det)
                            rulePreviewSection(det)
                            openedFilesSection(det)
                        }
                        .padding(12)
                    }

                    Divider()
                    submitActionFooter(det)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HIGEmptyState(
                    icon: loadingDetail ? "arrow.triangle.2.circlepath" : "tray",
                    title: loadingDetail ? "正在加载 CL 详情" : "选择一个 Pending CL",
                    caption: loadingDetail ? "正在读取文件状态与 CheckServer 预检规则…" : "在左侧边栏选择 CL 查看待提交文件、关联 TAPD 单子或执行测试提交。"
                ) {
                    if loadingDetail {
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func descriptionEditorSection(_ det: SubmitCLDetail) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(det.cl == "default" ? "提交描述（default CL 提交时将自动新建 CL）" : "CL \(det.cl) 提交描述（开始提交前将自动附带 [Submit By SubmitTool]）")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Button {
                    showTapdPicker.toggle()
                } label: {
                    Label("关联 TAPD", systemImage: "link.badge.plus")
                }
                .controlSize(.small)
                .disabled(state.submitLogStore.isRunning)
                .popover(isPresented: $showTapdPicker, arrowEdge: .bottom) {
                    TapdPickerPopover(
                        store: state.tapdStore,
                        onSelectP4Line: { p4Line in
                            applyTapdLineToDesc(p4Line)
                            showTapdPicker = false
                        },
                        onOpenBoard: {
                            showTapdPicker = false
                            openWindow(id: "tapd-float")
                        }
                    )
                }
                if det.cl != "default" {
                    Button("保存描述") {
                        saveDescription()
                    }
                    .controlSize(.small)
                    .disabled(state.submitLogStore.isRunning)

                    if det.opened.isEmpty {
                        Menu {
                            Button("删除空 CL", role: .destructive) {
                                showDeleteCLConfirm = true
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 12))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(state.submitLogStore.isRunning)
                    }
                }
            }

            TextEditor(text: descDraftBinding)
                .font(Theme.mono)
                .frame(height: 68)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: Theme.Metric.innerRadius).fill(Theme.wellBackground))
                .overlay(RoundedRectangle(cornerRadius: Theme.Metric.innerRadius).strokeBorder(Theme.borderStrong, lineWidth: 1))
        }
    }

    @ViewBuilder
    private func rulePreviewSection(_ det: SubmitCLDetail) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("CheckServer 预检规则匹配")
                    .font(.system(size: 11, weight: .semibold))
                if let src = det.rule_preview.rules_source {
                    Text(src == "server" ? "线上规则" : "本地兜底规则")
                        .font(.system(size: 9.5))
                        .foregroundStyle(src == "server" ? Color.green : Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.wellBackground))
                }
                Spacer()
            }

            if !det.rule_preview.conflict_checks.isEmpty {
                ForEach(det.rule_preview.conflict_checks) { c in
                    Text("互斥阻断：\(c.message)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.red)
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.08)))
                }
            }

            ForEach(det.warnings, id: \.self) { w in
                Text(w)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.orange)
            }

            if det.rule_preview.server_checks.isEmpty && det.rule_preview.auto_submit_checks.isEmpty {
                Text("未命中服务端 Jenkins 预检规则（可直接快速通过一致性校验并提交）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    ForEach(det.rule_preview.server_checks) { sc in
                        Text("预检：\(sc.check_name) (\(sc.matched_count ?? 0))")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.blue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.blue.opacity(0.11)))
                    }
                    ForEach(det.rule_preview.auto_submit_checks) { ac in
                        Text("提后自动：\(ac.check_name)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.green.opacity(0.11)))
                    }
                    Spacer()
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.border, lineWidth: 1))
    }

    @ViewBuilder
    private func openedFilesSection(_ det: SubmitCLDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("文件清单（Opened \(det.opened.count) · Shelved \(det.shelved.count)）")
                    .font(Theme.TypeStyle.sectionTitle)
                Button("全选") {
                    selectedFiles = Set(det.opened.map(\.depotFile))
                }
                .controlSize(.small)
                Button("清空") {
                    selectedFiles.removeAll()
                }
                .controlSize(.small)
                Spacer()

                Menu("移动到") {
                    Button("新建 CL…") {
                        moveSelectedFiles(to: "new")
                    }
                    if det.cl != "default" {
                        Button("default CL") {
                            moveSelectedFiles(to: "default")
                        }
                    }
                    let others = cls.filter { $0.cl != "default" && $0.cl != det.cl }
                    if !others.isEmpty {
                        Divider()
                        ForEach(others) { c in
                            Button("CL \(c.cl) · \(c.shortDesc)") {
                                moveSelectedFiles(to: c.cl)
                            }
                        }
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(selectedFiles.isEmpty || state.submitLogStore.isRunning)

                if det.cl != "default" {
                    Menu("Shelve") {
                        Button("刷新 Shelve") { shelveAction(delete: false) }
                            .disabled(det.opened.isEmpty)
                        if !det.shelved.isEmpty {
                            Button("删除 Shelve", role: .destructive) { shelveAction(delete: true) }
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(state.submitLogStore.isRunning || (det.opened.isEmpty && det.shelved.isEmpty))
                }

                Menu("回退") {
                    Button("还原未改动文件") {
                        revertUnchangedFiles()
                    }
                    .disabled(det.opened.isEmpty)
                    Divider()
                    Button("备份并回退选中 (\(selectedFiles.count))…", role: .destructive) {
                        showRevertConfirm = true
                    }
                    .disabled(selectedFiles.isEmpty)
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(state.submitLogStore.isRunning || det.opened.isEmpty)
            }

            VStack(spacing: 0) {
                if det.opened.isEmpty {
                    Text("（此 CL 暂无待提交文件）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(10)
                } else {
                    ForEach(det.opened.prefix(300)) { f in
                        let checked = selectedFiles.contains(f.depotFile)
                        HStack(spacing: 6) {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12))
                                .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                            Text(f.action)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(actionColor(f.action))
                                .frame(width: 42, alignment: .leading)
                            Text(f.streamPath)
                                .font(Theme.monoSmall)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if f.unresolved {
                                Text("冲突")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.red)
                            }
                            if f.stale {
                                Text("#\(f.haveRev)/#\(f.headRev)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Color.orange)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if checked {
                                selectedFiles.remove(f.depotFile)
                            } else {
                                selectedFiles.insert(f.depotFile)
                            }
                        }
                        Divider()
                    }
                    if det.opened.count > 300 {
                        Text("（界面仅展示前 300 条，共 \(det.opened.count) 条，提交/一致性守卫仍会全量校验所有文件）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.wellBackground))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    @ViewBuilder
    private func submitActionFooter(_ det: SubmitCLDetail) -> some View {
        HIGActionFooter {
            TextField("多人合提 CL（逗号分隔，可留空）", text: $multiCLInput)
                .textFieldStyle(.roundedBorder)
                .font(Theme.TypeStyle.caption)
                .frame(width: 195)

            Toggle("跳过检查", isOn: $skipCheck)
                .toggleStyle(.checkbox)
                .font(Theme.TypeStyle.caption)
                .foregroundStyle(.secondary)
                .fixedSize()

            Spacer()

            Button {
                showLogPane.toggle()
            } label: {
                Image(systemName: showLogPane ? "terminal.fill" : "terminal")
                    .font(.system(size: 12))
            }
            .controlSize(.regular)
            .help(showLogPane ? "收起执行日志" : "展开执行日志")

            if state.submitLogStore.isRunning && state.submitLogStore.canCancel {
                Button("停止检查") {
                    state.submitBridge.cancelActiveTask()
                }
                .controlSize(.regular)
                .fixedSize()
            }

            Button("开始测试") {
                startSubmitFlow(mode: "test")
            }
            .controlSize(.regular)
            .fixedSize()
            .disabled(
                state.submitLogStore.isRunning
                || det.opened.isEmpty
                || det.cl == "default"
                || !det.rule_preview.conflict_checks.isEmpty
                || skipCheck
            )

            Button {
                showSubmitConfirm = true
            } label: {
                Label(state.submitLogStore.isRunning ? "执行中…" : "开始提交", systemImage: "paperplane.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .fixedSize()
            .disabled(
                state.submitLogStore.isRunning
                || det.opened.isEmpty
                || (!skipCheck && !det.rule_preview.conflict_checks.isEmpty)
            )
        }
    }

    // MARK: - Tab 2: 对比入库

    private var reconcileTabBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("对比范围:")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Picker("", selection: $selectedPreset) {
                    ForEach(info?.reconcile_presets ?? []) { p in
                        Text(p.name).tag(p.name)
                    }
                }
                .labelsHidden()
                .frame(width: 260)
                .controlSize(.small)

                Button {
                    scanReconcile()
                } label: {
                    if scanningReconcile {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("扫描未检入改动", systemImage: "magnifyingglass")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(scanningReconcile || state.submitLogStore.isRunning)

                Spacer()
                Button("全选（排除 .bytes）") {
                    selectedReconcilePaths = Set(reconcileItems.filter { !$0.is_binary_artifact }.map(\.depotFile))
                }
                .controlSize(.mini)
                Button("清空") {
                    selectedReconcilePaths.removeAll()
                }
                .controlSize(.mini)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    if reconcileItems.isEmpty {
                        HIGEmptyState(
                            icon: "magnifyingglass",
                            title: "扫描工作区未检入改动",
                            caption: "查找当前预设目录下新增、修改或删除但尚未进 CL 的文件（已保留 POSIX 首斜杠，自动忽略 .DS_Store）。"
                        )
                        .padding(.top, 20)
                    } else {
                        ForEach(reconcileItems) { item in
                            let checked = selectedReconcilePaths.contains(item.depotFile)
                            HStack(spacing: 8) {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 12))
                                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                                Text(item.action)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(actionColor(item.action))
                                    .frame(width: 44, alignment: .leading)
                                Text(item.streamPath)
                                    .font(Theme.monoSmall)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                if item.is_binary_artifact {
                                    Text("谨慎：.bytes 产物")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(Color.orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if checked {
                                    selectedReconcilePaths.remove(item.depotFile)
                                } else {
                                    selectedReconcilePaths.insert(item.depotFile)
                                }
                            }
                            Divider()
                        }
                    }
                }
            }

            Divider()
            HStack(spacing: 8) {
                Text("目标 CL:")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Picker("", selection: $reconcileTargetCL) {
                    Text("自动新建 CL").tag("new")
                    Text("default CL").tag("default")
                    ForEach(cls.filter { $0.cl != "default" }) { c in
                        Text("CL \(c.cl) · \(c.shortDesc)").tag(c.cl)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
                .controlSize(.small)

                if reconcileTargetCL == "new" {
                    TextField("新 CL 描述", text: $reconcileNewDesc)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                }
                Spacer()
                Button("检入选中文件 (\(selectedReconcilePaths.count))") {
                    applyReconcile()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .fixedSize()
                .disabled(selectedReconcilePaths.isEmpty || state.submitLogStore.isRunning)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Theme.cardBackground)
        }
    }

    // MARK: - Tab 3: 同步更新

    private var syncTabBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("更新范围:")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Picker("", selection: $selectedPreset) {
                    ForEach(info?.reconcile_presets ?? []) { p in
                        Text(p.name).tag(p.name)
                    }
                }
                .labelsHidden()
                .frame(width: 280)
                .controlSize(.small)

                Toggle("强制覆盖 (Force Get)", isOn: $syncForce)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Spacer()

                Button {
                    runSync()
                } label: {
                    Label("开始同步拉新", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .fixedSize()
                .disabled(selectedPreset.isEmpty || state.submitLogStore.isRunning)
            }

            if let pr = (info?.reconcile_presets ?? []).first(where: { $0.name == selectedPreset }) {
                Text("包含路径（共 \(pr.include_paths.count) 条）：")
                    .font(.system(size: 11, weight: .semibold))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(pr.include_paths, id: \.self) { p in
                            Text(p)
                                .font(Theme.monoSmall)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.wellBackground))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 1))
            }
        }
        .padding(14)
    }

    // MARK: - 新建 CL 弹窗

    private var newCLModal: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建 Pending CL")
                .font(.system(size: 14, weight: .semibold))
            TextField("请输入提交描述（例如：[战斗] 技能调整）", text: $newCLDesc)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showNewCLSheet = false }
                Button("创建") {
                    let desc = newCLDesc.trimmingCharacters(in: .whitespacesAndNewlines)
                    showNewCLSheet = false
                    createNewCL(desc: desc.isEmpty ? "[Pending CL] Created by XYY_Mac_Helper" : desc)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    // MARK: - 动作桥接

    private func actionColor(_ act: String) -> Color {
        if act.contains("add") || act == "branch" { return Color.green }
        if act.contains("delete") { return Color.red }
        return Color.blue
    }

    private func refreshAll() {
        loadingInfo = true
        bannerError = nil
        let portArg = activePort.isEmpty ? nil : activePort
        let csArg = activeCheckServer.isEmpty ? nil : activeCheckServer
        Task {
            do {
                let inf = try await state.submitBridge.runJSON(
                    SubmitInfoResult.self,
                    workspace: workspaceRoot,
                    port: portArg,
                    client: activeClientOverride,
                    checkServer: csArg,
                    subcommandArgs: ["info", "--json"]
                )
                self.info = inf
                if self.activeEnvName.isEmpty { self.activeEnvName = inf.matched_env }
                if self.activePort.isEmpty { self.activePort = inf.p4port }
                if self.activeCheckServer.isEmpty { self.activeCheckServer = inf.check_server_url }
                if self.selectedPreset.isEmpty, let firstPreset = inf.reconcile_presets.first {
                    self.selectedPreset = firstPreset.name
                    self.reconcileNewDesc = firstPreset.descriptionTemplate.isEmpty ? "[config] 更新配置与资源" : firstPreset.descriptionTemplate
                }

                let listRes = try await state.submitBridge.runJSON(
                    SubmitCLListResult.self,
                    workspace: workspaceRoot,
                    port: portArg,
                    client: activeClientOverride,
                    checkServer: csArg,
                    subcommandArgs: ["list-cls", "--json"]
                )
                self.cls = listRes.cls
                self.loadingInfo = false

                if self.selectedCL.isEmpty || !listRes.cls.contains(where: { $0.cl == self.selectedCL }) {
                    let firstNonEmpty = listRes.cls.first(where: { $0.cl != "default" && $0.opened_count > 0 })
                        ?? listRes.cls.first(where: { $0.cl != "default" })
                        ?? listRes.cls.first
                    if let f = firstNonEmpty {
                        self.selectedCL = f.cl
                        loadCLDetail(f.cl)
                    }
                } else {
                    loadCLDetail(self.selectedCL)
                }
            } catch {
                self.loadingInfo = false
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func loadCLDetail(_ cl: String) {
        loadingDetail = true
        let portArg = activePort.isEmpty ? nil : activePort
        let csArg = activeCheckServer.isEmpty ? nil : activeCheckServer
        Task {
            do {
                let d = try await state.submitBridge.runJSON(
                    SubmitCLDetail.self,
                    workspace: workspaceRoot,
                    port: portArg,
                    client: activeClientOverride,
                    checkServer: csArg,
                    subcommandArgs: ["cl-detail", "--cl", cl, "--json"]
                )
                self.detail = d
                self.descDraft = d.description
                self.selectedFiles = Set(d.opened.map(\.depotFile))
                self.loadingDetail = false
            } catch {
                self.loadingDetail = false
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func createNewCL(desc: String) {
        Task {
            do {
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["create-cl", "--desc", desc, "--json"]
                )
                if let newCl = res.cl {
                    self.selectedCL = newCl
                    state.submitLogStore.appendLog(level: "OK", message: res.message ?? "已创建 CL \(newCl)")
                }
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func applyTapdLineToDesc(_ p4Line: String) {
        if let range = p4Line.range(of: "entry_id:") {
            let entryToken = String(p4Line[range.lowerBound...])
            if descDraft.contains(entryToken) {
                return
            }
        }
        let trimmed = descDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        descDraft = trimmed.isEmpty ? p4Line : "\(p4Line)\n\(trimmed)"
    }

    private func saveDescription() {
        let cl = selectedCL
        let desc = descDraft
        Task {
            do {
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["update-desc", "--cl", cl, "--desc", desc, "--json"]
                )
                state.submitLogStore.appendLog(level: "OK", message: res.message ?? "已更新 CL \(cl) 描述")
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func deleteCurrentCL() {
        let cl = selectedCL
        Task {
            do {
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["delete-cl", "--cl", cl, "--delete-shelf", "--json"]
                )
                state.submitLogStore.appendLog(level: "OK", message: res.message ?? "已删除 CL \(cl)")
                self.selectedCL = ""
                self.detail = nil
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func moveSelectedFiles(to target: String) {
        let files = Array(selectedFiles)
        Task {
            do {
                let jsonPath = try SubmitBridge.writeTempJSON(files)
                defer { try? FileManager.default.removeItem(atPath: jsonPath) }
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["move-files", "--target-cl", target, "--files-json", jsonPath, "--json"]
                )
                state.submitLogStore.appendLog(level: "OK", message: res.message ?? "移动完成")
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func revertUnchangedFiles() {
        let cl = selectedCL
        Task {
            do {
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["revert-files", "--cl", cl, "--unchanged-only", "--json"]
                )
                state.submitLogStore.appendLog(level: "OK", message: res.message ?? "已还原未改动文件")
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func revertSelectedFiles() {
        let cl = selectedCL
        let files = Array(selectedFiles)
        Task {
            do {
                let jsonPath = try SubmitBridge.writeTempJSON(files)
                defer { try? FileManager.default.removeItem(atPath: jsonPath) }
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["revert-files", "--cl", cl, "--files-json", jsonPath, "--json"]
                )
                state.submitLogStore.appendLog(level: "WARN", message: res.message ?? "已回退选中文件")
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func shelveAction(delete: Bool) {
        let cl = selectedCL
        var args = ["shelve", "--cl", cl]
        if delete { args.append("--delete") }
        args.append("--json")
        Task {
            do {
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: args
                )
                state.submitLogStore.appendLog(level: "OK", message: res.message ?? "Shelve 操作完成")
                loadCLDetail(cl)
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func startSubmitFlow(mode: String) {
        let cl = selectedCL
        let desc = descDraft
        let mcls = multiCLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["submit", "--cl", cl, "--mode", mode, "--desc", desc, "--stream"]
        if !mcls.isEmpty { args.append(contentsOf: ["--multi-cls", mcls]) }
        if skipCheck { args.append("--skip-check") }

        state.submitLogStore.beginRun(initialMessage: mode == "test" ? "[测试] 开始 CL \(cl) 仅检查流程…" : "[提交] 开始 CL \(cl) 提交前检查与一致性守卫流程…")
        Task {
            let _ = await state.submitBridge.runStream(
                workspace: workspaceRoot,
                port: activePort.isEmpty ? nil : activePort,
                client: activeClientOverride,
                checkServer: activeCheckServer.isEmpty ? nil : activeCheckServer,
                subcommandArgs: args,
                store: state.submitLogStore
            )
            refreshAll()
            state.refreshExporterScan()
        }
    }

    private func scanReconcile() {
        scanningReconcile = true
        bannerError = nil
        let preset = selectedPreset
        Task {
            do {
                let res = try await state.submitBridge.runJSON(
                    SubmitReconcilePreviewResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["reconcile-preview", "--preset", preset, "--json"]
                )
                self.reconcileItems = res.items
                self.selectedReconcilePaths = Set(res.items.filter { !$0.is_binary_artifact }.map(\.depotFile))
                self.scanningReconcile = false
                state.submitLogStore.appendLog(level: "INFO", message: "对比完成：发现 \(res.items.count) 个未检入变动文件")
            } catch {
                self.scanningReconcile = false
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func applyReconcile() {
        let chosen = reconcileItems
            .filter { selectedReconcilePaths.contains($0.depotFile) }
            .map { ["depotFile": $0.depotFile, "clientFile": $0.clientFile, "action": $0.action] }
        let target = reconcileTargetCL
        let desc = reconcileNewDesc
        Task {
            do {
                let jsonPath = try SubmitBridge.writeTempJSON(chosen)
                defer { try? FileManager.default.removeItem(atPath: jsonPath) }
                let res = try await state.submitBridge.runJSON(
                    SubmitActionResult.self,
                    workspace: workspaceRoot,
                    port: activePort.isEmpty ? nil : activePort,
                    client: activeClientOverride,
                    subcommandArgs: ["reconcile-apply", "--target-cl", target, "--new-desc", desc, "--files-json", jsonPath, "--json"]
                )
                state.submitLogStore.appendLog(level: "OK", message: res.message ?? "已检入文件")
                if let newCl = res.cl {
                    self.selectedCL = newCl
                    self.tab = .submit
                }
                self.reconcileItems = []
                self.selectedReconcilePaths.removeAll()
                refreshAll()
            } catch {
                self.bannerError = error.localizedDescription
            }
        }
    }

    private func runSync() {
        var args = ["sync-paths", "--preset", selectedPreset, "--stream"]
        if syncForce { args.append("--force") }
        state.submitLogStore.beginRun(initialMessage: "[同步] 开始拉新预设「\(selectedPreset)」…")
        Task {
            let _ = await state.submitBridge.runStream(
                workspace: workspaceRoot,
                port: activePort.isEmpty ? nil : activePort,
                client: activeClientOverride,
                checkServer: activeCheckServer.isEmpty ? nil : activeCheckServer,
                subcommandArgs: args,
                store: state.submitLogStore
            )
            refreshAll()
        }
    }
}

// MARK: - 底部实时检查进度与日志面板（仅订阅 SubmitLogStore）

private struct SubmitLogPane: View {
    @ObservedObject var store: SubmitLogStore
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(store.isRunning ? "检查与提交日志（阶段：\(store.phase)…）" : "检查与提交日志（拖拽上方分隔线可拉伸）")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                if !store.queueText.isEmpty {
                    Text(store.queueText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.orange)
                        .fixedSize()
                }
                if let ok = store.lastSuccess, let msg = store.lastMessage {
                    Text(msg)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ok ? Color.green : Color.red)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                if store.isRunning && store.canCancel {
                    Button("停止检查", action: onCancel)
                        .controlSize(.mini)
                        .fixedSize()
                }
                Button("清空日志") { store.clear() }
                    .controlSize(.mini)
                    .fixedSize()
            }

            if !store.checks.isEmpty || !store.submits.isEmpty {
                HStack(spacing: 8) {
                    ForEach(store.checks + store.submits) { job in
                        HStack(spacing: 5) {
                            StatusDot(on: job.status.lowercased() == "success", size: 6)
                            Text("\(job.check_name): \(job.status)")
                                .font(.system(size: 10.5))
                            if let url = URL(string: job.console_url), !job.console_url.isEmpty {
                                Button("Jenkins 日志") {
                                    NSWorkspace.shared.open(url)
                                }
                                .font(.system(size: 10))
                                .buttonStyle(.link)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.wellBackground))
                    }
                    Spacer()
                }
            }

            if !store.consistencyDiffs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("一致性守卫差异明细（已保留 Shelve 并中止提交）：")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.red)
                        ForEach(store.consistencyDiffs, id: \.self) { d in
                            Text("• \(d)")
                                .font(Theme.monoSmall)
                                .foregroundStyle(Color.red)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.06)))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if store.logs.isEmpty {
                            Text("（等待操作… 选择 CL 后可点「开始测试」或「开始提交」，全程带 CheckServer 与一致性守卫校验）")
                                .font(Theme.monoSmall)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.logs) { entry in
                                Text("[\(entry.ts)] \(entry.message)")
                                    .font(Theme.monoSmall)
                                    .foregroundStyle(entry.color)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(entry.id)
                            }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: store.logs.count) { _, _ in
                    if let last = store.logs.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.wellBackground))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 1))
        }
        .padding(.horizontal, Theme.Metric.windowPad)
        .padding(.vertical, 8)
        .background(Theme.cardBackground)
    }
}
