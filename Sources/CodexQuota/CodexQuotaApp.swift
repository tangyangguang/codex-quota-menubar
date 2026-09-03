import AppKit
import SwiftUI

extension Notification.Name {
    /// Dock 图标点击但历史窗口已不存在时，请求重新打开历史窗口。
    static let reopenHistoryWindow = Notification.Name("CodexQuota.reopenHistoryWindow")
    /// 菜单栏浮层关闭：界面层据此复位到默认面板（如退出设置页）。
    static let menuBarPanelDidClose = Notification.Name("CodexQuota.menuBarPanelDidClose")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 历史窗口关闭后应用回到 accessory 模式（Dock 无图标）；
        // 菜单栏项目始终保留，应用不退出。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    @objc private func windowWillClose(_ note: Notification) {
        guard let window = note.object as? NSWindow,
              window.title == "额度历史"
        else { return }
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    /// 点击 Dock 图标：历史窗口还在就前置（被其他窗口覆盖时方便切回），
    /// 已关闭则通知界面层重新打开。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let historyWindow = sender.windows.first(where: { $0.title == "额度历史" }) {
            sender.activate(ignoringOtherApps: true)
            historyWindow.makeKeyAndOrderFront(nil)
        } else {
            NotificationCenter.default.post(name: .reopenHistoryWindow, object: nil)
        }
        return true
    }
}

@main
@MainActor
struct CodexQuotaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @State private var isPanelPresented = false

    var body: some Scene {
        MenuBarExtra(isInserted: $isPanelPresented) {
            PopoverView(model: model)
                .onAppear {
                    model.panelDidAppear()
                }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "terminal")
                Text(model.menuBarLiveText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 48, alignment: .trailing)
                // 仅在刷新失败/数据陈旧时出现，不常驻占位；悬停有说明。
                if model.hasDataWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .frame(width: 11)
                }
            }
            .onAppear {
                model.startAutomaticRefresh()
            }
            .help(model.hasDataWarning
                  ? "额度刷新异常或数据不是最新（\(model.errorMessage ?? "点击查看")）"
                  : "Codex 额度")
            .accessibilityLabel("Codex 额度 \(model.menuBarAccessibilityText)")
            // 菜单栏按钮常驻，onChange 可靠感知浮层开关；关闭时通知界面复位。
            .onChange(of: isPanelPresented) { _, presented in
                if !presented {
                    NotificationCenter.default.post(name: .menuBarPanelDidClose, object: nil)
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("额度历史", id: "history") {
            HistoryView(model: model)
        }
        .defaultSize(width: 980, height: 720)
    }
}
