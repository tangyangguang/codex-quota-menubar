import AppKit
import Observation
import SwiftUI

/// Owns the public AppKit status item and its popover. No SwiftUI internals or bitmap rendering.
@MainActor
final class StatusBarController: NSObject {
    // Native cell measurement: “99.99%” + terminal is 73.5pt at 13pt; keep only a small margin.
    static let itemWidth: CGFloat = 78
    let statusItem: NSStatusItem
    let popover = NSPopover()
    private let model: AppModel
    private let openHistory: () -> Void

    init(model: AppModel, openHistory: @escaping () -> Void) {
        self.model = model
        self.openHistory = openHistory
        statusItem = NSStatusBar.system.statusItem(withLength: Self.itemWidth)
        super.init()
        popover.behavior = .transient
        popover.animates = false
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.alignment = .right
            button.lineBreakMode = .byTruncatingMiddle
            button.target = self
            button.action = #selector(togglePopover)
        }
        updateLabel()
        observeModel()
    }

    func close() {
        popover.performClose(nil)
    }

    @objc func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            close()
            return
        }
        // Determine size once per opening from the actual menu-bar screen, never from metric content.
        let height = Self.panelHeight(availableHeight: button.window?.screen?.visibleFrame.height ?? 850)
        let host = NSHostingController(rootView: PopoverView(model: model, panelHeight: height) { [weak self] in
            self?.close()
            self?.openHistory()
        })
        host.sizingOptions = []
        host.preferredContentSize = NSSize(width: 360, height: height)
        popover.contentViewController = host
        popover.contentSize = host.preferredContentSize
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        model.panelDidAppear()
    }

    static func panelHeight(availableHeight: CGFloat) -> CGFloat {
        min(620, max(280, availableHeight - 32))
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
        let text = NSAttributedString(string: model.menuBarLiveText, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        ])
        // Reuse the icon slot for warnings instead of reserving empty space beside every value.
        button.image = model.hasDataWarning
            ? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(hierarchicalColor: .systemOrange))
            : NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        button.attributedTitle = text
        button.toolTip = "Codex 额度 · \(model.menuBarAccessibilityText)"
            + (model.hasDataWarning ? "\n\(model.errorMessage ?? "数据不是最新")" : "")
        button.setAccessibilityLabel("Codex 额度 \(model.menuBarAccessibilityText)")
    }
}
