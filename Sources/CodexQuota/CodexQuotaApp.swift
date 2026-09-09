import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private var statusBar: StatusBarController?
    private var historyWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        statusBar = StatusBarController(model: model) { [weak self] in
            self?.showHistory()
        }
        model.startAutomaticRefresh()
    }

    private func installMainMenu() {
        // Preserve standard keyboard commands when the history window activates the app.
        let mainMenu = NSMenu()
        let sections: [(String, [(String, String, String)])] = [
            ("Codex 额度", [("退出 Codex 额度", "terminate:", "q")]),
            ("编辑", [("拷贝", "copy:", "c"), ("全选", "selectAll:", "a")]),
            ("窗口", [("关闭", "performClose:", "w"), ("最小化", "performMiniaturize:", "m")])
        ]
        for (title, commands) in sections {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            for (label, action, key) in commands {
                submenu.addItem(withTitle: label, action: Selector(action), keyEquivalent: key)
            }
            item.submenu = submenu
            mainMenu.addItem(item)
        }
        NSApp.mainMenu = mainMenu
    }

    private func showHistory() {
        statusBar?.close()
        model.requestHistory(model.isDisplayingCredits ? .credits : .windows)
        NSApp.setActivationPolicy(.regular)
        if historyWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "额度历史"
            window.isReleasedWhenClosed = false
            window.delegate = self
            let host = NSHostingController(rootView: HistoryView(model: model))
            host.sizingOptions = [.minSize]
            window.contentViewController = host
            window.setContentSize(NSSize(width: 900, height: 600))
            window.center()
            historyWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        historyWindow?.deminiaturize(nil)
        historyWindow?.makeKeyAndOrderFront(nil)
        historyWindow?.makeFirstResponder(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === historyWindow else { return }
        historyWindow = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showHistory()
        return true
    }
}

@main
@MainActor
struct CodexQuotaApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
