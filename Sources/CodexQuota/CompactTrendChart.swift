import SwiftUI
import Charts

/// 浮层里的紧凑趋势图。
/// 独立子视图 + Equatable：父视图（PopoverView）的任何状态变化（错误弹窗开合、
/// 刷新状态等）都不会触发 420 个点的 Chart 闭包重建；只有数据点真正变化才重绘。
struct CompactTrendChart: View, Equatable {
    enum Kind: Equatable {
        case percent
        case credits
    }

    struct Point: Equatable, Identifiable {
        let date: Date
        let value: Double
        var id: Double { date.timeIntervalSince1970 }
    }

    let points: [Point]
    let kind: Kind
    @State private var selectedDate: Date?

    nonisolated static func == (lhs: CompactTrendChart, rhs: CompactTrendChart) -> Bool {
        lhs.points == rhs.points && lhs.kind == rhs.kind
    }

    var body: some View {
        if points.count >= 2 {
            let ticks = Self.tickDates(first: points.first?.date, last: points.last?.date)
            Chart {
                ForEach(points) { point in
                    LineMark(
                        x: .value("时间", point.date),
                        y: .value(kind == .percent ? "剩余" : "Credits", point.value)
                    )
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(.tint)
                }
                if let selected = selectedPoint {
                    RuleMark(x: .value("选择时间", selected.date))
                        .foregroundStyle(.secondary)
                    PointMark(
                        x: .value("时间", selected.date),
                        y: .value(kind == .percent ? "剩余" : "Credits", selected.value)
                    )
                    .symbolSize(35)
                    .foregroundStyle(.tint)
                }
            }
            .chartYScale(domain: yDomain)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.18))
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            if kind == .percent {
                                Text("\(Int(number.rounded()))%")
                            } else {
                                Text(QuotaSnapshot.format(percent: number))
                            }
                        }
                    }
                }
            }
            .chartXAxis {
                if ticks.count == 5 {
                    let span = ticks[4].timeIntervalSince(ticks[0])
                    AxisMarks(preset: .aligned, values: Array(ticks[1...3])) { value in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.12))
                        if let date = value.as(Date.self) {
                            AxisValueLabel { label(date, span: span) }
                        }
                    }
                    AxisMarks(values: [ticks[0]]) { value in
                        if let date = value.as(Date.self) {
                            AxisValueLabel(anchor: .topLeading) { label(date, span: span) }
                        }
                    }
                    AxisMarks(values: [ticks[4]]) { value in
                        if let date = value.as(Date.self) {
                            AxisValueLabel(anchor: .topTrailing) { label(date, span: span) }
                        }
                    }
                }
            }
            .chartXSelection(value: $selectedDate)
            .frame(height: 112)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            .overlay(alignment: .topTrailing) {
                if let selected = selectedPoint {
                    Text(readout(for: selected))
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(Color.primary.opacity(0.08))
                        )
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .help("移动指针查看该时刻的\(kind == .percent ? "剩余额度" : "Credits")")
        } else {
            Text(kind == .percent
                 ? "历史正在累积，成功刷新两次后显示趋势。"
                 : "Credits 历史正在累积，成功刷新两次后显示趋势。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        }
    }

    /// 悬停点：未悬停时默认最新点，与旧版行为一致。
    private var selectedPoint: Point? {
        guard let target = selectedDate else { return points.last }
        return points.min {
            abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target))
        }
    }

    private var yDomain: ClosedRange<Double> {
        let values = points.map(\.value)
        if kind == .credits {
            guard let minimum = values.min(), let maximum = values.max() else { return 0...1 }
            let span = max(1, maximum - minimum)
            let lower = max(0, floor(minimum - span * 0.12))
            let upper = max(lower + 1, ceil(maximum + span * 0.08))
            return lower...upper
        }
        return HistoryChartScale.domain(values: values, focused: true)
    }

    private func readout(for point: Point) -> String {
        let time = Self.timeFormatter.string(from: point.date)
        if kind == .percent {
            return "\(time) \(QuotaSnapshot.format(percent: point.value))%"
        }
        return "\(time) \(QuotaSnapshot.format(percent: point.value))"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let hourFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    /// 5 个等分刻度（含首尾）：标签按实际跨度选格式，首尾锚定防溢出。
    private static func tickDates(first: Date?, last: Date?) -> [Date] {
        guard let first, let last, last.timeIntervalSince(first) > 60 else { return [] }
        let span = last.timeIntervalSince(first)
        return (0...4).map { first.addingTimeInterval(span * Double($0) / 4) }
    }

    private func label(_ date: Date, span: TimeInterval) -> some View {
        Text(span >= 36 * 3600
             ? Self.dayFormatter.string(from: date)
             : Self.hourFormatter.string(from: date))
            .font(.system(size: 9))
            .monospacedDigit()
    }
}
