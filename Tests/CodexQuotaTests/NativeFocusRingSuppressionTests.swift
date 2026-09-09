import AppKit
import Testing
@testable import CodexQuota

@MainActor
@Test func nativeFocusSuppressionOnlyChangesDrawingInsideProvidedTree() {
    let root = NSView()
    let group = NSView()
    let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    let outside = NSView()
    picker.addItems(withTitles: ["First", "Second"])
    picker.selectItem(at: 1)
    picker.focusRingType = .exterior
    outside.focusRingType = .exterior
    root.addSubview(group)
    group.addSubview(picker)
    picker.nextKeyView = outside
    let acceptedFocus = picker.acceptsFirstResponder

    NativeFocusRingSuppression.suppress(in: root)

    #expect(picker.focusRingType == .none)
    #expect(root.focusRingType == .none)
    #expect(group.focusRingType == .none)
    #expect(outside.focusRingType == .exterior)
    #expect(picker.acceptsFirstResponder == acceptedFocus)
    #expect(picker.nextKeyView === outside)
    #expect(picker.isEnabled)
    #expect(picker.indexOfSelectedItem == 1)
}
