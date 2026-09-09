import AppKit
import Observation
import SwiftUI

/// Native text uses its natural width. The panel owns its screen position independently.
@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    let statusItem: NSStatusItem
    let panel = QuotaPanel()
    private let model: AppModel
    private let openHistory: () -> Void
    private var outsideClickMonitor: Any?

    init(model: AppModel, openHistory: @escaping () -> Void) {
        self.model = model
        self.openHistory = openHistory
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        panel.delegate = self
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activeApplicationChanged(_:)),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        panel.onCancel = { [weak self] in self?.close() }
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.lineBreakMode = .byTruncatingMiddle
            button.target = self
            button.action = #selector(togglePopover)
        }
        updateLabel()
        observeModel()
    }

    @objc func close() {
        panel.orderOut(nil)
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    @objc private func activeApplicationChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        close()
    }

    func windowDidResignKey(_ notification: Notification) {
        // Let child menus/popovers take focus; only dismiss for another regular app window.
        // Outside-app clicks and application switches are handled independently above.
        Task { @MainActor [weak self] in
            guard let self, self.panel.isVisible, let next = NSApp.keyWindow,
                  next !== self.panel, next.styleMask.contains(.titled) else { return }
            self.close()
        }
    }

    private var statusButtonFrame: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    @objc func togglePopover() {
        guard let button = statusItem.button else { return }
        if panel.isVisible {
            close()
            return
        }
        let screen = button.window?.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 850)
        let height = Self.panelHeight(availableHeight: visibleFrame.height)
        let host = NSHostingController(rootView:
            PopoverView(model: model, panelHeight: height) { [weak self] in
                self?.close()
                self?.openHistory()
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        )
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setFrame(Self.panelFrame(buttonFrame: statusButtonFrame ?? visibleFrame,
                                       visibleFrame: visibleFrame), display: false)
        panel.makeKeyAndOrderFront(nil)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        model.panelDidAppear()
    }

    static func panelHeight(availableHeight: CGFloat) -> CGFloat {
        min(620, max(280, availableHeight - 32))
    }

    static func panelFrame(buttonFrame: NSRect, visibleFrame: NSRect) -> NSRect {
        let width: CGFloat = 360
        let height = panelHeight(availableHeight: visibleFrame.height)
        let x = min(max(buttonFrame.maxX - width / 2, visibleFrame.minX + 8), visibleFrame.maxX - width - 8)
        return NSRect(x: x, y: visibleFrame.maxY - height - 6, width: width, height: height)
    }

    private func observeModel() {
        withObservationTracking {
            _ = model.menuBarLiveText
            _ = model.hasDataWarning
            _ = model.menuBarAccessibilityText
            _ = model.errorMessage
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.updateLabel()
                self.observeModel()
            }
        }
    }

    private func updateLabel() {
        guard let button = statusItem.button else { return }
        button.image = model.hasDataWarning
            ? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(hierarchicalColor: .systemOrange))
            : NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        button.attributedTitle = NSAttributedString(string: model.menuBarLiveText, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        ])
        button.toolTip = "Codex 额度 · \(model.menuBarAccessibilityText)"
            + (model.hasDataWarning ? "\n\(model.errorMessage ?? "数据不是最新")" : "")
        button.setAccessibilityLabel("Codex 额度 \(model.menuBarAccessibilityText)")
    }
}

@MainActor
final class QuotaPanel: NSPanel {
    var onCancel: (() -> Void)?
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
