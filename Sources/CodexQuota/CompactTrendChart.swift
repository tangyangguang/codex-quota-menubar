import SwiftUI
import Charts

/// 浮层里的紧凑趋势图。
/// 标题读数和选点状态都在子视图内；父视图的错误弹窗、刷新状态等变化不会
/// 无谓重建图表。Equatable 同时比较数据、指标标题和范围，避免控件状态过期。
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
    let title: String
    let days: Int
    let selectDays: (Int) -> Void
    @State private var selectedDate: Date?

    nonisolated static func == (lhs: CompactTrendChart, rhs: CompactTrendChart) -> Bool {
        lhs.points == rhs.points && lhs.kind == rhs.kind
            && lhs.title == rhs.title && lhs.days == rhs.days
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    // 单行截断：长窗口名称（如 "GPT-5.3-Codex-Spark · 周窗口趋势"）换行
                    // 会让标题行变高，切换指标时整个浮层尺寸跟着跳动。
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if points.count >= 2, let selected = selectedPoint {
                    Text(Self.readout(for: selected, kind: kind))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("趋势读数：\(Self.readout(for: selected, kind: kind))")
                }
                rangePicker.fixedSize()
            }
            plot
        }
    }

    private var rangePicker: some View {
        HStack(spacing: 2) {
            ForEach([(1, "24H"), (7, "7D")], id: \.0) { value, label in
                Button { selectDays(value) } label: {
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .frame(width: 34, height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(days == value ? Color.accentColor.opacity(0.18) : Color.clear)
                        )
                        .foregroundStyle(days == value ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
    }

    @ViewBuilder
    private var plot: some View {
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
        } else {
            Text(kind == .percent
                 ? "历史正在累积，成功刷新两次后显示趋势。"
                 : "Credits 历史正在累积，成功刷新两次后显示趋势。")
                .font(.caption)
                .foregroundStyle(.secondary)
                // 与有数据时的图表容器同高（112 + 上下各 10 内边距），
                // 切换到历史不足的指标时浮层高度不变，不产生位置跳动。
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        }
    }

    /// 未选点时默认最新样本；选点时使用最近的实际观测值，不插值。
    private var selectedPoint: Point? {
        Self.selectedPoint(in: points, at: selectedDate)
    }

    static func selectedPoint(in points: [Point], at target: Date?) -> Point? {
        guard let target else { return points.last }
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

    static func readout(for point: Point, kind: Kind) -> String {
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
