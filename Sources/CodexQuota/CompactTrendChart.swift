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

    /// 悬停读数行在组件本地坐标系中的真实中心 y，
    /// 供图表覆盖层在同一水平位置绘制跟随光标的读数，避免与图表重叠。
    private struct ReadoutAnchor {
        let centerY: CGFloat
    }
    @State private var readoutAnchor: ReadoutAnchor?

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
            readoutRow
            plot
        }
        .coordinateSpace(name: "compactChart")
    }

    /// 第二行读数：未悬停时固定显示最新值；悬停时隐藏，
    /// 由图表覆盖层在完全相同的行位置绘制跟随光标的读数。
    private var readoutRow: some View {
        Text(selectedPoint.map { Self.readout(for: $0, kind: kind) } ?? "暂无趋势读数")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .frame(height: 14)
            .opacity(selectedDate == nil ? 1 : 0)
            .accessibilityLabel("趋势读数：\(selectedPoint.map { Self.readout(for: $0, kind: kind) } ?? "暂无")")
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateReadoutAnchor(proxy) }
                        .onChange(of: proxy.size) { _, _ in updateReadoutAnchor(proxy) }
                }
            )
    }

    private func updateReadoutAnchor(_ proxy: GeometryProxy) {
        let frame = proxy.frame(in: .named("compactChart"))
        readoutAnchor = ReadoutAnchor(centerY: frame.midY)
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
                // 悬停十字线、高亮点和跟随读数统一由 chartOverlay 绘制：
                // 鼠标移动时只刷新覆盖层，不触发整张图表的布局。
                // 未悬停不画任何标记，避免末端同色竖线被误读为额度跳变。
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
                // 十字线与跟随读数都在这一个覆盖层里，光标 x 坐标就地取得，
                // 不跨子树传递，保证鼠标移动时读数实时跟随。
                GeometryReader { geometry in
                    if let selectedDate,
                       let selected = selectedPoint,
                       let plot = proxy.plotFrame.map({ geometry[$0] }),
                       let x = proxy.position(forX: selectedDate),
                       let y = proxy.position(forY: selected.value) {
                        let centerX = plot.minX + x
                        let centerY = plot.minY + y
                        Path { path in
                            path.move(to: CGPoint(x: centerX, y: plot.minY))
                            path.addLine(to: CGPoint(x: centerX, y: plot.maxY))
                            path.move(to: CGPoint(x: plot.minX, y: centerY))
                            path.addLine(to: CGPoint(x: plot.maxX, y: centerY))
                        }
                        .stroke(Color.primary.opacity(0.2),
                                style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .position(x: centerX, y: centerY)
                        // 读数绘制在真实的第二行中心（与未悬停时同一水平位置），
                        // 不与图表重叠；左右按绘图区宽度钳制（图表内边距 10pt）。
                        if let anchor = readoutAnchor {
                            let text = Self.readout(for: selected, kind: kind)
                            let halfWidth = Self.readoutTextWidth(text) / 2
                            let clampedX = min(max(centerX, plot.minX + halfWidth),
                                               plot.maxX - halfWidth)
                            // 读数行中心（组件命名坐标）换算到图表覆盖层的局部坐标。
                            let chartFrame = geometry.frame(in: .named("compactChart"))
                            let readoutY = anchor.centerY - chartFrame.minY
                            Text(text)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .position(x: clampedX, y: readoutY)
                        }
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
