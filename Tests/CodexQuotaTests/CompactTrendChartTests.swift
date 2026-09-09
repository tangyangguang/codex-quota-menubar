import Foundation
import Testing
@testable import CodexQuota

@MainActor
@Test func compactTrendReadoutUsesLatestOrNearestObservedSample() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let points = [
        CompactTrendChart.Point(date: start, value: 80),
        CompactTrendChart.Point(date: start.addingTimeInterval(60), value: 68.5)
    ]
    #expect(CompactTrendChart.selectedPoint(in: points, at: nil) == points.last)
    #expect(CompactTrendChart.selectedPoint(in: points, at: start.addingTimeInterval(40)) == points.last)
    #expect(CompactTrendChart.selectedPoint(in: points, at: start.addingTimeInterval(-60)) == points.first)
    #expect(CompactTrendChart.selectedPoint(in: points, at: start.addingTimeInterval(120)) == points.last)
    #expect(CompactTrendChart.selectedPoint(in: [], at: nil) == nil)
}

@MainActor
@Test func compactTrendReadoutPreservesPercentAndCreditsUnits() {
    let point = CompactTrendChart.Point(date: Date(), value: 68.5)
    #expect(CompactTrendChart.readout(for: point, kind: .percent).hasSuffix(" 68.5%"))
    #expect(CompactTrendChart.readout(for: point, kind: .credits).hasSuffix(" 68.5"))
    #expect(!CompactTrendChart.readout(for: point, kind: .credits).contains("%"))
}

@MainActor
@Test func compactTrendEqualityIncludesHeaderAndRangeWithoutDataChanges() {
    let points = [CompactTrendChart.Point(date: Date(), value: 68.5)]
    func chart(title: String = "周窗口趋势", days: Int = 7, kind: CompactTrendChart.Kind = .percent) -> CompactTrendChart {
        CompactTrendChart(points: points, kind: kind, title: title, days: days, selectDays: { _ in })
    }
    #expect(chart() == chart())
    #expect(chart() != chart(days: 1))
    #expect(chart() != chart(title: "5 小时窗口趋势"))
    #expect(chart() != chart(kind: .credits))
}
