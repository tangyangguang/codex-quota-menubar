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

    /// 读数行边界与悬停光标位置，用于让读数文字跟随竖线水平移动。
    private struct FloatingAnchors: Equatable {
        var row: Anchor<CGRect>?
        var cursor: Anchor<CGRect>?
    }

    private struct FloatingAnchorsKey: PreferenceKey {
        static let defaultValue: FloatingAnchors? = nil
        static func reduce(value: inout FloatingAnchors?, nextValue: () -> FloatingAnchors?) {
            guard let next = nextValue() else { return }
            var merged = value ?? FloatingAnchors()
            if let row = next.row { merged.row = row }
            if let cursor = next.cursor { merged.cursor = cursor }
            value = merged
        }
    }

    nonisolated static func == (lhs: CompactTrendChart, rhs: CompactTrendChart) -> Bool {
        lhs.points == rhs.points && lhs.kind == rhs.kind
            && lhs.title == rhs.title && lhs.days == rhs.days
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(title)
                Spacer(minLength: 0)
                rangePicker.fixedSize()
            }
            .frame(height: 20)
            // A dedicated, constant-height readout keeps long titles and Credits values independent.
            Text(selectedPoint.map { Self.readout(for: $0, kind: kind) } ?? "暂无趋势读数")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 14)
                // 悬停时这行文字由底部覆盖层绘制并跟随光标，这里保留占位维持行高。
                .opacity(selectedDate == nil ? 1 : 0)
                .accessibilityLabel("趋势读数：\(selectedPoint.map { Self.readout(for: $0, kind: kind) } ?? "暂无")")
                .anchorPreference(key: FloatingAnchorsKey.self, value: .bounds) { FloatingAnchors(row: $0) }
            plot
        }
        .overlayPreferenceValue(FloatingAnchorsKey.self) { anchors in
            floatingReadout(anchors: anchors)
        }
    }

    /// 悬停时把读数绘制在第二行：水平方向跟随时间竖线（中心对齐），
    /// 靠近左右边界时钳制在行内，不溢出图表卡片。
    @ViewBuilder
    private func floatingReadout(anchors: FloatingAnchors?) -> some View {
        if selectedDate != nil,
           let point = selectedPoint,
           let row = anchors?.row,
           let cursor = anchors?.cursor {
            GeometryReader { proxy in
                let rowRect = proxy[row]
                let cursorPoint = proxy[cursor]
                let text = Self.readout(for: point, kind: kind)
                let halfWidth = Self.readoutTextWidth(text) / 2 + 2
                let centerX = min(max(cursorPoint.midX, rowRect.minX + halfWidth),
                                  rowRect.maxX - halfWidth)
                Text(text)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .position(x: centerX, y: rowRect.midY)
            }
            .allowsHitTesting(false)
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
                // 仅在指针悬停时显示十字定位：竖线对时间、横线对数值。
                // 未悬停不画标记，避免末端同色竖线/圆点被误读为额度跳变。
                // 线条刻意用低透明度中性虚线，弱于数据线，不喧宾夺主。
                if let selected = selectedPoint, selectedDate != nil {
                    RuleMark(x: .value("选择时间", selected.date))
                        .foregroundStyle(Color.primary.opacity(0.2))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    RuleMark(y: .value("选择数值", selected.value))
                        .foregroundStyle(Color.primary.opacity(0.2))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    PointMark(
                        x: .value("时间", selected.date),
                        y: .value(kind == .percent ? "剩余" : "Credits", selected.value)
                    )
                    .symbolSize(25)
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
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let selectedDate,
                       let plot = proxy.plotFrame.map({ geometry[$0] }),
                       let x = proxy.position(forX: selectedDate) {
                        Color.clear
                            .frame(width: 1, height: 1)
                            .position(x: plot.minX + x, y: plot.midY)
                            .anchorPreference(
                                key: FloatingAnchorsKey.self,
                                value: .bounds
                            ) { FloatingAnchors(cursor: $0) }
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(height: 112)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        } else {
            Text(kind == .percent
                 ? "历史正在累积，成功刷新两次后显示趋势。"
                 : "Credits 历史正在累积，成功刷新两次后显示趋势。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 112)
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

    /// 估算读数文字宽度，用于在跟随光标时做左右边界钳制。
    /// 只含时间与数字等简单字符，按实际使用的等宽数字字体测量，留 4pt 余量。
    static func readoutTextWidth(_ text: String) -> CGFloat {
        // 略大于 caption2 的实际字号也无妨：高估宽度只会让边界钳制更保守。
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        return (text as NSString).size(withAttributes: [.font: font]).width + 4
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
