import SwiftUI
import AppKit

// MARK: - 设计令牌
//
// 一版克制的控制台风格：浅灰卡片浮在窗口底色上，圆角 10，1px 描边，
// 状态用「色点 + 文字」而不是整块上色；危险动作用红色描边按钮 + 二次确认，
// 不用满屏大红块。数字和路径一律等宽字体，方便竖着扫。

enum Theme {
    enum Metric {
        static let windowPad: CGFloat = 18
        static let cardPad: CGFloat = 14
        static let cardRadius: CGFloat = 10
        static let innerRadius: CGFloat = 7
        static let controlRadius: CGFloat = 6
        static let gap: CGFloat = 12
        static let rowGap: CGFloat = 8
        static let sectionGap: CGFloat = 16
    }

    enum TypeStyle {
        static let pageTitle = Font.system(size: 17, weight: .semibold)
        static let sectionTitle = Font.system(size: 12.5, weight: .semibold)
        static let cardTitle = Font.system(size: 12.5, weight: .semibold)
        static let body = Font.system(size: 12)
        static let caption = Font.system(size: 11)
        static let micro = Font.system(size: 10, weight: .medium)
    }

    static var canvasBackground: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    static var headerBackground: Color {
        Color(nsColor: .controlBackgroundColor).opacity(0.65)
    }

    /// 卡片底：比窗口底色略亮一档
    static var cardBackground: Color {
        Color(nsColor: .controlBackgroundColor)
    }

    /// 输入框 / 日志区的底
    static var wellBackground: Color {
        Color(nsColor: .textBackgroundColor)
    }

    static var border: Color { Color.primary.opacity(0.09) }
    static var borderStrong: Color { Color.primary.opacity(0.16) }

    /// macOS HIG 统一悬浮与按压反馈色（自适应浅/深色模式）
    static var hoverFill: Color { Color.primary.opacity(0.055) }
    static var hoverFillStrong: Color { Color.primary.opacity(0.095) }
    static var pressFill: Color { Color.primary.opacity(0.13) }
    static var hoverBorder: Color { Color.primary.opacity(0.24) }
    static let hoverAnimation: Animation = .easeOut(duration: 0.12)

    static func statusColor(_ on: Bool) -> Color { on ? .green : Color.secondary }

    static let mono = Font.system(size: 11, design: .monospaced)
    static let monoSmall = Font.system(size: 10, design: .monospaced)

    /// 把长路径缩成 "…/client/unity"
    static func shortenPath(_ path: String, keep: Int = 2) -> String {
        guard !path.isEmpty else { return "—" }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count > keep else { return path }
        return "…/" + parts.suffix(keep).joined(separator: "/")
    }
}

// MARK: - 卡片

struct Card<Content: View, Trailing: View>: View {
    let title: String
    var icon: String? = nil
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metric.rowGap) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                trailing()
            }
            content()
        }
        .padding(Theme.Metric.cardPad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metric.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metric.cardRadius, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }
}

extension Card where Trailing == EmptyView {
    init(title: String, icon: String? = nil, subtitle: String? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, icon: icon, subtitle: subtitle,
                  trailing: { EmptyView() }, content: content)
    }
}

// MARK: - 状态点

struct StatusDot: View {
    let on: Bool
    var size: CGFloat = 9
    var pulsing: Bool = false

    var body: some View {
        ZStack {
            if on && pulsing {
                Circle()
                    .fill(Theme.statusColor(on).opacity(0.22))
                    .frame(width: size * 1.9, height: size * 1.9)
            }
            Circle()
                .fill(Theme.statusColor(on))
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.2, height: size * 2.2)
    }
}

// MARK: - 键值行

struct KV: View {
    let key: String
    let value: String
    var mono: Bool = true
    var tint: Color? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(mono ? Theme.mono : .system(size: 11))
                .foregroundStyle(tint ?? .primary)
                .textSelection(.enabled)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 小标签

struct Pill: View {
    let text: String
    var color: Color = .secondary
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(filled ? Color.white : color)
            .background(
                Capsule().fill(filled ? color : color.opacity(0.13))
            )
    }
}

// MARK: - 日志台

struct ConsoleView: View {
    let text: String
    var minHeight: CGFloat = 150
    var onClear: (() -> Void)? = nil

    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(text.isEmpty ? "（空）" : text)
                    .font(Theme.mono)
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .background(Theme.wellBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metric.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metric.innerRadius, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }
}

// MARK: - macOS HIG 全局悬浮反馈体系（按钮 / 图标 / 列表行 / 卡片）

struct HIGPushButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HIGPushButtonBody(
            configuration: configuration,
            controlSize: controlSize,
            isEnabled: isEnabled
        )
    }
}

private struct HIGPushButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let controlSize: ControlSize
    let isEnabled: Bool
    @State private var hovering = false

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini: return 10.5
        case .small: return 11.5
        case .large: return 13
        default: return 12
        }
    }

    private var hPad: CGFloat {
        switch controlSize {
        case .mini: return 7
        case .small: return 9
        case .large: return 14
        default: return 11
        }
    }

    private var vPad: CGFloat {
        switch controlSize {
        case .mini: return 2.5
        case .small: return 3.5
        case .large: return 7
        default: return 5
        }
    }

    private var radius: CGFloat {
        switch controlSize {
        case .mini: return 5
        case .small: return 6
        case .large: return 8
        default: return 6.5
        }
    }

    var body: some View {
        let isDestructive = configuration.role == .destructive
        let activeHover = hovering && isEnabled
        let activePress = configuration.isPressed && isEnabled

        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(isDestructive ? Color.red : Color.primary)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(isDestructive ? Color.red.opacity(0.08) : Theme.cardBackground)
                    if activePress {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(isDestructive ? Color.red.opacity(0.14) : Theme.pressFill)
                    } else if activeHover {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(isDestructive ? Color.red.opacity(0.08) : Theme.hoverFill)
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isDestructive
                            ? Color.red.opacity(activeHover ? 0.55 : 0.32)
                            : (activeHover ? Theme.hoverBorder : Theme.borderStrong),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(isEnabled ? 0.045 : 0), radius: 0.7, x: 0, y: 0.5)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .animation(Theme.hoverAnimation, value: activeHover)
            .animation(Theme.hoverAnimation, value: activePress)
            .onHover { hovering = $0 }
    }
}

struct HIGProminentButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HIGProminentButtonBody(
            configuration: configuration,
            controlSize: controlSize,
            isEnabled: isEnabled
        )
    }
}

private struct HIGProminentButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let controlSize: ControlSize
    let isEnabled: Bool
    @State private var hovering = false

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini: return 10.5
        case .small: return 11.5
        case .large: return 13
        default: return 12
        }
    }

    private var hPad: CGFloat {
        switch controlSize {
        case .mini: return 8
        case .small: return 10
        case .large: return 16
        default: return 12
        }
    }

    private var vPad: CGFloat {
        switch controlSize {
        case .mini: return 2.5
        case .small: return 4
        case .large: return 7
        default: return 5
        }
    }

    private var radius: CGFloat {
        switch controlSize {
        case .mini: return 5
        case .small: return 6
        case .large: return 8
        default: return 6.5
        }
    }

    var body: some View {
        let activeHover = hovering && isEnabled
        let activePress = configuration.isPressed && isEnabled

        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.tint)
                    if activePress {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.black.opacity(0.16))
                    } else if activeHover {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.white.opacity(0.14))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(activeHover ? 0.28 : 0.12), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(activeHover ? 0.14 : 0.08), radius: activeHover ? 2 : 1, x: 0, y: 1)
            .opacity(isEnabled ? 1 : 0.42)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .animation(Theme.hoverAnimation, value: activeHover)
            .animation(Theme.hoverAnimation, value: activePress)
            .onHover { hovering = $0 }
    }
}

struct HIGIconButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = Theme.Metric.controlRadius
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HIGIconButtonBody(
            configuration: configuration,
            cornerRadius: cornerRadius,
            isEnabled: isEnabled
        )
    }
}

private struct HIGIconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat
    let isEnabled: Bool
    @State private var hovering = false

    var body: some View {
        let activeHover = hovering && isEnabled
        let activePress = configuration.isPressed && isEnabled

        configuration.label
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(activePress ? Theme.pressFill : (activeHover ? Theme.hoverFillStrong : Color.clear))
            )
            .foregroundStyle(activeHover ? Color.primary : Color.secondary)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(Theme.hoverAnimation, value: activeHover)
            .animation(Theme.hoverAnimation, value: activePress)
            .onHover { hovering = $0 }
    }
}

private struct HIGHoverRowModifier: ViewModifier {
    let selected: Bool
    let cornerRadius: CGFloat
    let paintSelected: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        let fill: Color = {
            if selected {
                return paintSelected
                    ? Color.accentColor.opacity(hovering ? 0.15 : 0.09)
                    : Color.clear
            }
            return hovering ? Theme.hoverFill : Color.clear
        }()

        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .contentShape(Rectangle())
            .animation(Theme.hoverAnimation, value: hovering)
            .onHover { hovering = $0 }
    }
}

private struct HIGHoverCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let baseFill: Color
    let baseBorder: Color
    let selected: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.12) : baseFill)
                    if hovering {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Theme.hoverFill)
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(hovering ? Theme.hoverBorder : baseBorder, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(Theme.hoverAnimation, value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    /// 列表行 / 可点击条目的 macOS HIG 悬浮反馈（`paintSelected = false` 用于原生 `List` 避免覆盖系统蓝选态）
    func higHoverRow(selected: Bool = false, cornerRadius: CGFloat = 0, paintSelected: Bool = false) -> some View {
        modifier(HIGHoverRowModifier(selected: selected, cornerRadius: cornerRadius, paintSelected: paintSelected))
    }

    /// 可点击卡片 / 书签条目的 macOS HIG 悬浮反馈
    func higHoverCard(
        cornerRadius: CGFloat = Theme.Metric.innerRadius,
        baseFill: Color = Theme.cardBackground,
        baseBorder: Color = Theme.border,
        selected: Bool = false
    ) -> some View {
        modifier(HIGHoverCardModifier(cornerRadius: cornerRadius, baseFill: baseFill, baseBorder: baseBorder, selected: selected))
    }
}

// MARK: - 图标按钮（卡片头部用）

struct MiniButton: View {
    let icon: String
    let help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20, height: 18)
        }
        .buttonStyle(HIGIconButtonStyle())
        .help(help)
    }
}

// MARK: - 危险按钮

struct DangerButton: View {
    let title: String
    var systemImage: String? = nil
    var enabled: Bool = true
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        let activeHover = hovering && enabled
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 10, weight: .semibold)) }
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.red : Color.secondary)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.red.opacity(enabled ? (activeHover ? 0.18 : 0.10) : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.red.opacity(enabled ? (activeHover ? 0.58 : 0.35) : 0.12), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.6)
        .animation(Theme.hoverAnimation, value: activeHover)
        .onHover { hovering = $0 }
    }
}


// MARK: - 注入状态的统一文案（主窗口与设置页共用，避免两处说法不一致）

struct InjectStatusPills: View {
    let summary: InjectSummary
    let syncedCount: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            if summary.contentOK {
                Pill(text: "内容一致", color: .green)
            } else {
                Pill(text: "内容 \(syncedCount)/\(total) 一致", color: .orange)
            }
            p4Pill
            if summary.patchesPending > 0 {
                Pill(text: "\(summary.patchesPending) 个工程补丁待打", color: .orange)
            }
            if !summary.patchProblems.isEmpty {
                Pill(text: "补丁锚点冲突", color: .red)
                    .help(summary.patchProblems.joined(separator: "\n"))
            }
        }
    }

    @ViewBuilder
    private var p4Pill: some View {
        if let err = summary.p4Error {
            Pill(text: "P4 未确认", color: .secondary).help(err)
        } else if !summary.p4Known {
            Pill(text: "P4 检查中…", color: .secondary)
        } else if !summary.notInP4.isEmpty {
            Pill(text: "\(summary.notInP4.count) 个未纳入 P4", color: .red)
                .help("这些文件没有在任何 CL 里，下次 sync / clean 会被删掉：\n" + summary.notInP4.joined(separator: "\n"))
        } else if !summary.mixedCLs.isEmpty {
            Pill(text: "分散在 CL " + summary.mixedCLs.joined(separator: " / "), color: .orange)
        } else if let cl = summary.openedCL {
            Pill(text: cl == "depot" ? "已在 depot" : (cl == "default" ? "在 default CL" : "CL \(cl) ✓"),
                 color: cl == "default" ? .orange : .green)
        }
    }
}

// MARK: - Unified Apple macOS HIG Primitives

struct HIGPageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var iconColor: Color = .accentColor
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Metric.controlRadius, style: .continuous)
                                .fill(iconColor.opacity(0.12))
                        )
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Theme.TypeStyle.pageTitle)
                        .fixedSize()
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Theme.TypeStyle.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 10)
                trailing()
            }
            .padding(.horizontal, Theme.Metric.windowPad)
            .padding(.vertical, 11)
            .background(Theme.headerBackground)

            Divider()
        }
    }
}

extension HIGPageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, icon: String? = nil, iconColor: Color = .accentColor) {
        self.init(title: title, subtitle: subtitle, icon: icon, iconColor: iconColor) { EmptyView() }
    }
}

struct HIGSegmentBar<Item: Identifiable & Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var badge: ((Item) -> Int?)? = nil

    @State private var hoveredItem: Item? = nil

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let active = selection == item
                let hovered = hoveredItem == item
                let count = badge?(item)
                Button {
                    selection = item
                } label: {
                    HStack(spacing: 4) {
                        Text(title(item))
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                        if let count, count > 0 {
                            Text("\(count)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(active ? Color.white.opacity(0.24) : Color.primary.opacity(0.08))
                                )
                        }
                    }
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: Theme.Metric.controlRadius, style: .continuous)
                                .fill(active ? Color.accentColor : (hovered ? Theme.hoverFill : Color.clear))
                            if active && hovered {
                                RoundedRectangle(cornerRadius: Theme.Metric.controlRadius, style: .continuous)
                                    .fill(Color.white.opacity(0.12))
                            }
                        }
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Metric.controlRadius, style: .continuous))
                    .animation(Theme.hoverAnimation, value: hovered)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .onHover { isOver in
                    if isOver {
                        hoveredItem = item
                    } else if hoveredItem == item {
                        hoveredItem = nil
                    }
                }
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.wellBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .fixedSize()
    }
}

struct HIGSearchField: View {
    let prompt: String
    @Binding var text: String

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(Theme.TypeStyle.body)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                }
                .buttonStyle(HIGIconButtonStyle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Theme.Metric.innerRadius, style: .continuous)
                .fill(Theme.wellBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metric.innerRadius, style: .continuous)
                .strokeBorder(hovering ? Theme.hoverBorder : Theme.borderStrong, lineWidth: 1)
        )
        .animation(Theme.hoverAnimation, value: hovering)
        .onHover { hovering = $0 }
    }
}

struct HIGEmptyState<ActionContent: View>: View {
    let icon: String
    var iconColor: Color = .secondary
    let title: String
    var caption: String? = nil
    @ViewBuilder var action: () -> ActionContent

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundStyle(iconColor)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            action()
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

extension HIGEmptyState where ActionContent == EmptyView {
    init(icon: String, iconColor: Color = .secondary, title: String, caption: String? = nil) {
        self.init(icon: icon, iconColor: iconColor, title: title, caption: caption) { EmptyView() }
    }
}

struct HIGActionFooter<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                content()
            }
            .padding(.horizontal, Theme.Metric.windowPad)
            .padding(.vertical, 10)
            .background(Theme.headerBackground)
        }
    }
}

struct HIGSettingRow<Accessory: View>: View {
    let icon: String
    var iconColor: Color = .secondary
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Metric.controlRadius, style: .continuous)
                        .fill(iconColor.opacity(0.11))
                )
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.TypeStyle.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 10)
            accessory()
        }
        .padding(.vertical, 4)
    }
}
