import AppKit
import SwiftUI

/// SwiftUI 的 focusEffectDisabled 不覆盖原生 NSPopUpButton 等控件。
/// 仅修改当前承载窗口的绘制属性，不改 firstResponder、键盘链或全局控件行为。
struct NativeFocusRingSuppression: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.scheduleSuppression()
    }

    static func suppress(in view: NSView) {
        view.focusRingType = .none
        for child in view.subviews {
            suppress(in: child)
        }
    }

    final class ProbeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleSuppression()
        }

        func scheduleSuppression() {
            // 等同一次 SwiftUI 更新中的原生子控件挂载完毕；不轮询、不监听全局窗口。
            DispatchQueue.main.async { [weak self] in
                guard let root = self?.window?.contentView else { return }
                NativeFocusRingSuppression.suppress(in: root)
            }
        }
    }
}
