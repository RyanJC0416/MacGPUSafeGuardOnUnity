import SwiftUI
import AppKit
import Combine

@main
@MainActor
struct XYYMacHelperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state: AppState

    init() {
        // 必须在 AppState() 初始化**之前**跑：AppState 的 @Published 初值就是在这里读出来的，
        // 晚一步就会把空的 xyy.* 读进去，老域的配置白搬。
        DefaultsKey.migrateLegacyDefaultsIfNeeded()
        let s = AppState()
        _state = StateObject(wrappedValue: s)
        delegate.setupStatusItem(with: s)
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            MainWindow()
                .environmentObject(state)
                .frame(minWidth: 740, minHeight: 580, alignment: .top)
        }
        .defaultSize(width: 780, height: 720)
        .defaultPosition(.center)

        WindowGroup(id: "settings") {
            SettingsWindow()
                .environmentObject(state)
        }
        .defaultSize(width: 720, height: 580)
        .defaultPosition(.center)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            for win in NSApp.windows where win.canBecomeKey {
                Self.recoverIfOffscreen(win)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApp.activate(ignoringOtherApps: true)
            for win in NSApp.windows where win.canBecomeKey {
                Self.recoverIfOffscreen(win)
                win.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    func setupStatusItem(with state: AppState) {
        self.state = state

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = MenuBarIconRenderer.image(for: state.iconState)
            btn.imagePosition = .imageOnly
            btn.imageScaling = .scaleProportionallyDown
            btn.toolTip = "XYY_Mac_Helper"
        }
        item.menu = buildMenu()
        self.statusItem = item

        state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateMenu() }
            .store(in: &cancellables)
    }

    private enum MenuTag: Int { case show = 1, killInfo, toggle, refresh, killEditor, killHub, update, quit }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ sel: Selector?, _ tag: MenuTag, key: String = "") {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            item.target = self
            item.tag = tag.rawValue
            menu.addItem(item)
        }

        add("打开主窗口", #selector(showWindow), .show)
        add("上次拦截：—", nil, .killInfo)
        menu.item(withTag: MenuTag.killInfo.rawValue)?.isEnabled = false
        menu.addItem(.separator())
        add("卡死监控", #selector(toggleWatchdog), .toggle)
        add("刷新状态", #selector(refreshWatchdog), .refresh)
        menu.addItem(.separator())
        add("结束 Unity Editor…", #selector(killEditor), .killEditor)
        add("结束 Unity Hub…", #selector(killHub), .killHub)
        menu.addItem(.separator())
        add("检查更新…", #selector(checkForUpdatesMenu), .update)
        menu.addItem(.separator())
        add("退出 XYY_Mac_Helper", #selector(quitApp), .quit, key: "q")
        return menu
    }

    // 用 tag 找菜单项：以前按标题找 "Check for Updates…"，标题一变成 "Checking…" 就再也找不到了
    private func updateMenu() {
        guard let menu = statusItem?.menu, let state = state else { return }
        if let btn = statusItem?.button {
            btn.image = MenuBarIconRenderer.image(for: state.iconState)
        }
        if let killInfo = menu.item(withTag: MenuTag.killInfo.rawValue) {
            killInfo.title = state.lastKillEvent.map { "上次拦截：\(Self.shortFmt.string(from: $0.date))" } ?? "上次拦截：—"
        }
        if let toggle = menu.item(withTag: MenuTag.toggle.rawValue) {
            toggle.title = state.watchdogStatus.running ? "卡死监控：运行中" : "卡死监控：已关闭"
            toggle.state = state.watchdogStatus.running ? .on : .off
        }
        let editorOn = state.unityProcesses.editorRunning
        menu.item(withTag: MenuTag.killEditor.rawValue)?.isEnabled = editorOn
        menu.item(withTag: MenuTag.killHub.rawValue)?.isEnabled = state.unityProcesses.hubRunning
        if let updateItem = menu.item(withTag: MenuTag.update.rawValue) {
            switch state.updateStatus {
            case .checking:
                updateItem.title = "正在检查更新…"; updateItem.isEnabled = false
            case .available(let version, _):
                updateItem.title = "更新到 v\(version)"; updateItem.isEnabled = true
            case .downloading, .installing:
                updateItem.title = "正在更新…"; updateItem.isEnabled = false
            default:
                updateItem.title = "检查更新…"; updateItem.isEnabled = true
            }
        }
    }

    @objc private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for win in NSApp.windows where win.canBecomeKey {
            win.makeKeyAndOrderFront(nil)
            Self.recoverIfOffscreen(win)
        }
    }

    @objc private func toggleWatchdog() {
        if state?.watchdogStatus.running == true {
            state?.deactivateWatchdog()
        } else {
            state?.activateWatchdog()
        }
    }

    @objc private func refreshWatchdog() {
        state?.refreshWatchdog()
    }

    @objc private func killEditor() {
        guard confirm("结束 Unity Editor？", "未保存的改动会丢失。会先保存诊断快照。") else { return }
        state?.killUnityEditor()
    }

    private func confirm(_ title: String, _ info: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.alertStyle = .warning
        a.addButton(withTitle: "结束")
        a.addButton(withTitle: "取消")
        a.buttons.first?.hasDestructiveAction = true
        return a.runModal() == .alertFirstButtonReturn
    }

    @objc private func killHub() {
        guard confirm("结束 Unity Hub？", "Hub 会被强制退出。") else { return }
        state?.killUnityHub()
    }

    @objc private func checkForUpdatesMenu() {
        state?.checkForUpdates()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if state?.watchdogStatus.running == true {
            _ = Watchdog.stop()
        }
    }

    private static let shortFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static func recoverIfOffscreen(_ window: NSWindow) {
        let frame = window.frame
        let onAnyScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
        guard !onAnyScreen, let main = NSScreen.main else { return }
        let v = main.visibleFrame
        let newOrigin = NSPoint(
            x: v.midX - frame.width / 2,
            y: v.midY - frame.height / 2
        )
        window.setFrameOrigin(newOrigin)
    }
}

enum MenuBarIconRenderer {
    static func image(for state: WatchdogIconState) -> NSImage {
        let s: CGFloat = 18
        let img = NSImage(size: NSSize(width: s, height: s))
        img.isTemplate = (state != .recentKill)
        img.lockFocus()

        let ctx = NSGraphicsContext.current!.cgContext
        let color: NSColor = state == .recentKill ? .systemRed : .controlTextColor
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.5)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: s * 0.50, y: s * 0.93))
        path.addCurve(to: CGPoint(x: s * 0.10, y: s * 0.78), control1: CGPoint(x: s * 0.32, y: s * 0.93), control2: CGPoint(x: s * 0.10, y: s * 0.88))
        path.addLine(to: CGPoint(x: s * 0.10, y: s * 0.45))
        path.addCurve(to: CGPoint(x: s * 0.50, y: s * 0.05), control1: CGPoint(x: s * 0.10, y: s * 0.22), control2: CGPoint(x: s * 0.28, y: s * 0.05))
        path.addCurve(to: CGPoint(x: s * 0.90, y: s * 0.45), control1: CGPoint(x: s * 0.72, y: s * 0.05), control2: CGPoint(x: s * 0.90, y: s * 0.22))
        path.addLine(to: CGPoint(x: s * 0.90, y: s * 0.78))
        path.addCurve(to: CGPoint(x: s * 0.50, y: s * 0.93), control1: CGPoint(x: s * 0.90, y: s * 0.88), control2: CGPoint(x: s * 0.68, y: s * 0.93))
        path.closeSubpath()

        ctx.addPath(path)
        ctx.strokePath()

        let str = "MAC" as NSString
        let font = NSFont.systemFont(ofSize: 5.5, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .kern: -0.3,
        ]
        let textSize = str.size(withAttributes: attrs)
        let textRect = NSRect(
            x: (s - textSize.width) / 2,
            y: (s - textSize.height) / 2 - 0.5,
            width: textSize.width,
            height: textSize.height
        )
        str.draw(in: textRect, withAttributes: attrs)

        img.unlockFocus()
        return img
    }
}
