import AppKit
import SwiftUI
import Testing
@testable import CodexQuota

@MainActor
@Test func compactChartKeepsOuterSizeAcrossUnitsLabelsAndEmptyStates() {
    _ = NSApplication.shared
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let variants: [(CompactTrendChart.Kind, String, [Double])] = [
        (.percent, "周窗口趋势", []),
        (.percent, "周窗口趋势", [68.5]),
        (.percent, "周窗口趋势", [68.5, 69]),
        (.percent, String(repeating: "很长的窗口名称", count: 8), [0, 100]),
        (.credits, "Credits 趋势", [0, 0]),
        (.credits, "Credits 趋势", [123456789, 123456790])
    ]
    for (kind, title, values) in variants {
        let points = values.enumerated().map { index, value in
            CompactTrendChart.Point(date: start.addingTimeInterval(Double(index) * 86400), value: value)
        }
        let host = NSHostingView(rootView: CompactTrendChart(
            points: points, kind: kind, title: title, days: 7, selectDays: { _ in }
        ).frame(width: 320))
        #expect(host.fittingSize.width == 320)
        #expect(host.fittingSize.height == 174)
    }
}

@MainActor
@Test func compactStatusSlotFitsFullPrecisionPercentagesWithoutExcessPadding() throws {
    _ = NSApplication.shared
    let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    #expect(StatusBarController.itemWidth <= 80)
    for symbol in ["terminal", "exclamationmark.triangle.fill"] {
        let image = try #require(NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
        for value in ["0%", "100%", "99.99%", "120.5", "∞"] {
            let textWidth = NSAttributedString(string: value, attributes: [.font: font]).size().width
            #expect(textWidth + image.size.width + 8 <= StatusBarController.itemWidth)
        }
    }
}

@MainActor
@Test func panelFitsScreenWithoutDependingOnSelectedMetric() {
    #expect(StatusBarController.panelHeight(availableHeight: 850) == 620)
    #expect(StatusBarController.panelHeight(availableHeight: 600) == 568)
    #expect(StatusBarController.panelHeight(availableHeight: 400) == 368)
}

private struct StablePanelProvider: QuotaProviding {
    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot {
        QuotaSnapshot(
            windows: [
                RateWindow(usedPercent: 31.5, windowMinutes: 10080, resetsAt: Date(),
                           kind: .weekly, limitID: "fixture", label: nil, role: .primary),
                RateWindow(usedPercent: 0, windowMinutes: 300, resetsAt: Date(),
                           kind: .short, limitID: "fixture-short", label: "A much longer fixture name", role: .primary)
            ], additionalBucketCount: 2, resetCredits: nil,
            credits: CreditsInfo(hasCredits: true, unlimited: false, balance: "123456789.12"),
            observedAt: Date(), source: .appServer
        )
    }
    func inspectInstallations() async -> [CodexInstallation] { [] }
}

@MainActor
@Test func panelSizeIsStableWhileSwitchingWindowsAndCredits() async throws {
    _ = NSApplication.shared
    let suite = "CodexQuotaLayoutTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(provider: StablePanelProvider(), defaults: defaults)
    let host = NSHostingView(rootView: PopoverView(model: model))
    #expect(host.fittingSize == NSSize(width: 360, height: 620))
    model.refresh()
    let deadline = Date().addingTimeInterval(2)
    while model.isRefreshing && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    let snapshot = try #require(model.displaySnapshot)
    for id in snapshot.windows.map(\.streamID) + [AppModel.creditsMetricID] {
        model.selectMetric(id: id)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize == NSSize(width: 360, height: 620))
    }
}
