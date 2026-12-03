import SwiftUI
import AppKit

// MARK: - Window Level & Opacity Bridge

private struct TapdWindowAccessor: NSViewRepresentable {
    let alwaysOnTop: Bool
    let opacity: Double

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            if let win = view?.window {
                apply(to: win)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            if let win = nsView?.window {
                apply(to: win)
            }
        }
    }

    private func apply(to win: NSWindow) {
        let targetLevel: NSWindow.Level = alwaysOnTop ? .floating : .normal
        if win.level != targetLevel {
            win.level = targetLevel
        }
        if alwaysOnTop {
            win.collectionBehavior.insert(.moveToActiveSpace)
        } else {
            win.collectionBehavior.remove(.moveToActiveSpace)
        }
        let clamped = max(0.35, min(1.0, opacity))
        if abs(win.alphaValue - clamped) > 0.005 {
            win.alphaValue = clamped
        }
    }
}

// MARK: - Main Floating Kanban Window

struct TapdWidgetView: View {
    @EnvironmentObject var state: AppState
    let isFloatingWindow: Bool

    @State private var filter: TapdFilterMode = .active
    @State private var query: String = ""
    @State private var showSettings = false

    // Settings draft
    @State private var draftWs = "54710807"
    @State private var draftOwner = ""
    @State private var draftAutoMins = "10"
    @State private var draftOnlyLeaf = true
    @State private var draftOnTop = true
    @State private var draftOpacity = 0.95

    init(isFloatingWindow: Bool = false) {
        self.isFloatingWindow = isFloatingWindow
    }

    var body: some View {
        TapdWidgetContent(
            store: state.tapdStore,
            isFloatingWindow: isFloatingWindow,
            filter: $filter,
            query: $query,
            showSettings: $showSettings,
            draftWs: $draftWs,
            draftOwner: $draftOwner,
            draftAutoMins: $draftAutoMins,
            draftOnlyLeaf: $draftOnlyLeaf,
            draftOnTop: $draftOnTop,
            draftOpacity: $draftOpacity
        )
    }
}

private struct TapdWidgetContent: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var store: TapdStore
    let isFloatingWindow: Bool
    @Binding var filter: TapdFilterMode
    @Binding var query: String
    @Binding var showSettings: Bool
    @Binding var draftWs: String
    @Binding var draftOwner: String
    @Binding var draftAutoMins: String
    @Binding var draftOnlyLeaf: Bool
    @Binding var draftOnTop: Bool
    @Binding var draftOpacity: Double

    private var visibleItems: [TapdItem] {
        store.filteredItems(filter: filter, query: query)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                headerBar

                if showSettings {
                    settingsDrawer
                    Divider()
                }

                if isFloatingWindow ? !store.config.collapsed : true {
                    filterBar
                    Divider()
                    listArea
                    Divider()
                    footerBar
                }
            }
            .background(Theme.canvasBackground)

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.82)))
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.toastMessage)
        .background(
            Group {
                if isFloatingWindow {
                    TapdWindowAccessor(
                        alwaysOnTop: store.config.always_on_top,
                        opacity: store.config.opacity
                    )
                }
            }
        )
        .frame(
            minWidth: isFloatingWindow ? 380 : nil,
            minHeight: isFloatingWindow ? (store.config.collapsed ? 48 : 360) : nil
        )
        .onAppear {
            loadDrafts()
            if store.isAuthorized && store.items.isEmpty {
                store.refresh(fromUser: false)
            }
        }
    }

    @ViewBuilder
    private var headerBar: some View {
        if isFloatingWindow {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.blue)

                    Text("TAPD 浮窗")
                        .font(.system(size: 13, weight: .semibold))

                    Pill(text: "\(store.activeCount) 个进行中", color: .blue)

                    if !store.updatedAt.isEmpty {
                        Text("更新于 \(store.updatedAt)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button {
                        var next = store.config
                        next.always_on_top.toggle()
                        store.saveConfig(next)
                    } label: {
                        Image(systemName: store.config.always_on_top ? "pin.fill" : "pin")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(store.config.always_on_top ? Color.accentColor : .secondary)
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help(store.config.always_on_top ? "取消窗口置顶" : "窗口置顶")

                    Button {
                        store.refresh(fromUser: true)
                    } label: {
                        if store.isRefreshing {
                            ProgressView().controlSize(.mini).frame(width: 24, height: 22)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .frame(width: 24, height: 22)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.isRefreshing)
                    .help("立即刷新 TAPD 单子")

                    Button {
                        loadDrafts()
                        withAnimation(.easeInOut(duration: 0.15)) { showSettings.toggle() }
                    } label: {
                        Image(systemName: showSettings ? "gearshape.fill" : "gearshape")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(showSettings ? Color.accentColor : .secondary)
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help("看板设置与 MCP 授权")

                    Button {
                        var next = store.config
                        next.collapsed.toggle()
                        store.saveConfig(next)
                    } label: {
                        Image(systemName: store.config.collapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help(store.config.collapsed ? "展开看板" : "折叠看板")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Theme.headerBackground)
                Divider()
            }
        } else {
            HIGPageHeader(
                title: "TAPD 看板",
                subtitle: store.updatedAt.isEmpty
                    ? "本人需求 / 任务 / 缺陷 · 一键复制 P4 关联或改状态"
                    : "更新于 \(store.updatedAt) · Workspace \(store.config.workspace_id)",
                icon: "checklist",
                iconColor: .blue
            ) {
                HStack(spacing: 8) {
                    Pill(text: "\(store.activeCount) 个进行中", color: .blue)

                    Button {
                        openWindow(id: "tapd-float")
                    } label: {
                        Label("弹出浮窗", systemImage: "macwindow.on.rectangle")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("打开独立置顶透明浮窗")

                    Button {
                        loadDrafts()
                        withAnimation(.easeInOut(duration: 0.15)) { showSettings.toggle() }
                    } label: {
                        Label("设置", systemImage: showSettings ? "gearshape.fill" : "gearshape")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                    .fixedSize()

                    Button {
                        store.refresh(fromUser: true)
                    } label: {
                        if store.isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("刷新", systemImage: "arrow.clockwise")
                                .font(.system(size: 11))
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.isRefreshing)
                }
            }
        }
    }

    @ViewBuilder
    private var filterBar: some View {
        if isFloatingWindow {
            VStack(spacing: 7) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HIGSegmentBar(
                        items: TapdFilterMode.allCases,
                        selection: $filter,
                        title: { $0.title }
                    )
                }
                HIGSearchField(prompt: "搜索标题 / 单号 / 状态…", text: $query)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        } else {
            HStack(spacing: 10) {
                HIGSearchField(prompt: "搜索标题 / 单号 / 状态…", text: $query)
                    .frame(minWidth: 200, maxWidth: 340)
                Spacer(minLength: 8)
                HIGSegmentBar(
                    items: TapdFilterMode.allCases,
                    selection: $filter,
                    title: { $0.title }
                )
            }
            .padding(.horizontal, Theme.Metric.windowPad)
            .padding(.vertical, 9)
        }
    }

    private var settingsDrawer: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: store.isAuthorized ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(store.isAuthorized ? .green : .orange)
                Text(store.isAuthorized ? "TAPD 授权：已授权，可直接拉取并改单子状态" : "TAPD 授权：未登录（点右侧按钮完成浏览器授权）")
                    .font(.system(size: 11))
                    .foregroundStyle(store.isAuthorized ? Color.primary : Color.orange)
                Spacer()
                if store.isLoggingIn {
                    Button("取消授权") {
                        store.cancelLogin()
                    }
                    .controlSize(.small)
                } else {
                    Button(store.isAuthorized ? "重新授权" : "MCP 授权登录") {
                        store.startLogin()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Workspace ID")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("54710807", text: $draftWs)
                        .textFieldStyle(.roundedBorder)
                        .font(Theme.mono)
                }
                GridRow {
                    Text("处理人 (owner)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("留空自动取当前登录人；多人用分号分隔", text: $draftOwner)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                }
                GridRow {
                    Text("自动刷新 (分)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        TextField("10", text: $draftAutoMins)
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.mono)
                            .frame(width: 64)
                        Toggle("仅叶子节点", isOn: $draftOnlyLeaf)
                            .font(.system(size: 11))
                            .toggleStyle(.checkbox)
                        Toggle("窗口置顶", isOn: $draftOnTop)
                            .font(.system(size: 11))
                            .toggleStyle(.checkbox)
                    }
                }
                GridRow {
                    Text("窗口透明度")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Slider(value: $draftOpacity, in: 0.35...1.0, step: 0.05) { editing in
                            if !editing {
                                var live = store.config
                                live.opacity = draftOpacity
                                store.saveConfig(live)
                            }
                        }
                        .onChange(of: draftOpacity) { _, val in
                            var live = store.config
                            live.opacity = val
                            store.saveConfig(live)
                        }
                        Text("\(Int((draftOpacity * 100).rounded()))%")
                            .font(Theme.monoSmall)
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
            }

            HStack {
                if let err = store.lastError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                Button("关闭") {
                    showSettings = false
                }
                .controlSize(.small)

                Button("保存并刷新") {
                    saveDraftsAndRefresh()
                    showSettings = false
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(Theme.cardBackground.opacity(0.65))
    }

    @ViewBuilder
    private var listArea: some View {
        if !store.isAuthorized && visibleItems.isEmpty {
            HIGEmptyState(
                icon: "person.badge.key.fill",
                iconColor: .blue,
                title: "尚未授权 TAPD MCP",
                caption: "在浏览器完成一次 OAuth 登录，即可同步本人需求 / 任务 / 缺陷，一键复制 P4 关联描述或更新单子状态。"
            ) {
                if store.isLoggingIn {
                    Button("授权中… 点击取消") {
                        store.cancelLogin()
                    }
                    .controlSize(.small)
                } else {
                    Button("MCP 授权登录") {
                        store.startLogin()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
            }
        } else if visibleItems.isEmpty {
            HIGEmptyState(
                icon: "tray",
                title: "当前筛选条件下没有 TAPD 单子",
                caption: store.lastError?.isEmpty == false ? store.lastError : "可尝试切换顶部筛选状态或清空搜索关键词。"
            )
        } else {
            ScrollView {
                if isFloatingWindow {
                    LazyVStack(spacing: 8) {
                        ForEach(visibleItems) { item in
                            TapdItemCard(
                                item: item,
                                workspaceId: store.config.workspace_id,
                                isBusy: store.busyItemIds.contains(item.id),
                                onCopyP4: { _ = store.copyP4(item: item) },
                                onOp: { store.performOp(item: item) }
                            )
                        }
                    }
                    .padding(10)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 320, maximum: 520), spacing: 10, alignment: .top)],
                        spacing: 10
                    ) {
                        ForEach(visibleItems) { item in
                            TapdItemCard(
                                item: item,
                                workspaceId: store.config.workspace_id,
                                isBusy: store.busyItemIds.contains(item.id),
                                onCopyP4: { _ = store.copyP4(item: item) },
                                onOp: { store.performOp(item: item) }
                            )
                        }
                    }
                    .padding(Theme.Metric.windowPad)
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("显示 \(visibleItems.count) / 共 \(store.items.count) 条")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if !store.config.owner.isEmpty {
                Text("· 处理人: \(store.config.owner)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text("P4 格式: [STORY/BUG id] 标题 entry_type:... entry_id:...")
                .font(Theme.monoSmall)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func loadDrafts() {
        let cfg = store.config
        draftWs = cfg.workspace_id.isEmpty ? "54710807" : cfg.workspace_id
        draftOwner = cfg.owner
        draftAutoMins = String(cfg.auto_refresh_minutes)
        draftOnlyLeaf = cfg.only_leaf
        draftOnTop = cfg.always_on_top
        draftOpacity = cfg.opacity
    }

    private func saveDraftsAndRefresh() {
        var next = store.config
        let ws = draftWs.trimmingCharacters(in: .whitespacesAndNewlines)
        next.workspace_id = ws.isEmpty ? "54710807" : ws
        next.owner = draftOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mins = Int(draftAutoMins.trimmingCharacters(in: .whitespacesAndNewlines)) {
            next.auto_refresh_minutes = max(0, mins)
        }
        next.only_leaf = draftOnlyLeaf
        next.always_on_top = draftOnTop
        next.opacity = draftOpacity
        store.saveConfig(next, reloadAfter: true)
    }
}

// MARK: - Card Row

private struct TapdItemCard: View {
    let item: TapdItem
    let workspaceId: String
    let isBusy: Bool
    let onCopyP4: () -> Void
    let onOp: () -> Void

    @State private var hoveringTitle = false

    private var tier: Int { item.urgencyTier() }

    private var accentColor: Color {
        switch tier {
        case 0: return .red
        case 1: return .orange
        case 3: return .purple
        case 4: return .indigo
        default:
            if item.isBug { return .pink }
            if item.type == "task" { return .teal }
            return .blue
        }
    }

    private var statusColor: Color {
        if item.isDone { return .secondary }
        if item.isHold { return .orange }
        if item.isStarted { return .green }
        return .blue
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(accentColor.opacity(item.isActive ? 0.85 : 0.35))
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Pill(
                        text: item.typeLabel,
                        color: item.isBug ? .red : (item.type == "task" ? .teal : .blue)
                    )
                    Text(item.idBadgeText)
                        .font(Theme.monoSmall)
                        .foregroundStyle(.secondary)

                    if !item.priorityLabel.isEmpty {
                        Pill(text: item.priorityLabel, color: .orange)
                    }

                    Pill(text: item.statusLabel, color: statusColor)

                    Spacer(minLength: 4)

                    Button {
                        onCopyP4()
                    } label: {
                        Label("P4", systemImage: "doc.on.doc")
                            .font(.system(size: 10.5))
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .help("复制 P4 提交关联文本")

                    if item.isActive {
                        Button {
                            onOp()
                        } label: {
                            if isBusy {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text(item.opLabel)
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                        }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                        .tint(item.isStarted ? .green : .blue)
                        .disabled(isBusy)
                        .help(item.isStarted ? "标记为已完成/已实现/已解决" : "标记为开始处理")
                    }
                }

                Button {
                    if let url = item.tapdWebURL(workspaceId: workspaceId) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Text(item.name.isEmpty ? "(无标题)" : item.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(hoveringTitle ? Color.accentColor : Color.primary)
                        .underline(hoveringTitle)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .onHover { hoveringTitle = $0 }
                .help("在浏览器中打开 TAPD 详情")

                HStack(spacing: 10) {
                    if !item.begin.isEmpty {
                        Text("开始 \(item.begin)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    if !item.due.isEmpty {
                        Text("截止 \(item.due)\(tier == 0 ? "（已逾期）" : (tier == 1 ? "（今天）" : ""))")
                            .font(.system(size: 10, weight: tier == 0 || tier == 1 ? .semibold : .regular))
                            .foregroundStyle(tier == 0 ? Color.red : (tier == 1 ? Color.orange : Color.secondary))
                    }
                    Spacer()
                    if !item.owner.isEmpty {
                        Text(item.owner.trimmingCharacters(in: CharacterSet(charactersIn: "; ")))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tier == 0 ? Color.red.opacity(0.06) : Theme.cardBackground)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tier == 0 ? Color.red.opacity(0.32) : Theme.border, lineWidth: 1)
        )
    }
}

// MARK: - SubmitView Picker Popover

struct TapdPickerPopover: View {
    @ObservedObject var store: TapdStore
    let onSelectP4Line: (String) -> Void
    let onOpenBoard: () -> Void

    @State private var query = ""
    @State private var mode: TapdFilterMode = .active

    private var filtered: [TapdItem] {
        store.filteredItems(filter: mode, query: query)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("关联 TAPD 单子到 CL 描述")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    store.refresh(fromUser: true)
                } label: {
                    if store.isRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(.borderless)
                .disabled(store.isRefreshing || !store.isAuthorized)

                Button("打开看板") {
                    onOpenBoard()
                }
                .controlSize(.mini)
            }

            HStack(spacing: 8) {
                HIGSearchField(prompt: "搜索标题或单号…", text: $query)

                HIGSegmentBar(
                    items: [TapdFilterMode.active, TapdFilterMode.all],
                    selection: $mode,
                    title: { $0.title }
                )
            }

            if !store.isAuthorized {
                VStack(spacing: 8) {
                    Text("尚未登录 TAPD MCP，无法拉取名下单子")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if store.isLoggingIn {
                        Button("授权中… 点击取消") { store.cancelLogin() }
                            .controlSize(.small)
                    } else {
                        Button("MCP 授权登录") { store.startLogin() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if filtered.isEmpty {
                VStack(spacing: 6) {
                    Text("没有匹配的单子")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if let err = store.lastError, !err.isEmpty {
                        Text(err)
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filtered) { item in
                            Button {
                                let line = TapdP4Formatter.build(
                                    type: item.type,
                                    id: item.id,
                                    name: item.name,
                                    workspaceId: store.config.workspace_id
                                )
                                onSelectP4Line(line)
                            } label: {
                                HStack(spacing: 6) {
                                    Pill(
                                        text: item.typeLabel,
                                        color: item.isBug ? .red : (item.type == "task" ? .teal : .blue)
                                    )
                                    Text(item.idBadgeText)
                                        .font(Theme.monoSmall)
                                        .foregroundStyle(.secondary)
                                    Text(item.name)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Pill(text: item.statusLabel, color: item.isStarted ? .green : .secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.cardBackground))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 240)
            }
        }
        .padding(12)
        .frame(width: 440)
        .onAppear {
            if store.isAuthorized && store.items.isEmpty {
                store.refresh(fromUser: false)
            }
        }
    }
}
