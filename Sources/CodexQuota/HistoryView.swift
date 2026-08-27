import AppKit
import Charts
import SwiftUI

private enum HistorySection: String, CaseIterable, Identifiable {
    case trend
    case resets
    case raw

    var id: String { rawValue }

    var label: String {
        switch self {
        case .trend: return "趋势"
        case .resets: return "重置事件"
        case .raw: return "原始记录"
        }
    }
}

struct HistoryView: View {
    @Bindable var model: AppModel
    @State private var range: HistoryRange = .day
    @State private var dataKind: HistoryDataKind = .windows
    @State private var section: HistorySection = .trend
    @State private var visibleStreamIDs: Set<String> = []
    @State private var selectedDate: Date?
    @State private var focusesYAxis = true
    @State private var rawFilter: RawHistoryFilter = .all
    @State private var isLoadingMoreRaw = false
    @State private var isLoadingMoreCreditsRaw = false
    @State private var selectedCreditsDate: Date?

    private struct LoadRequest: Hashable {
        let range: String
        let revision: Int
        let accountKey: String?
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm:ss"
        return formatter
    }()

    private var visiblePoints: [HistoryPoint] {
        model.historyPoints.filter { visibleStreamIDs.contains($0.streamID) }
    }

    private var streamsByID: [String: HistoryStream] {
        Dictionary(uniqueKeysWithValues: model.historyStreams.map { ($0.id, $0) })
    }

    private var streamNames: [String: String] {
        streamsByID.mapValues(\.displayName)
    }

    private var filteredRawSamples: [RawHistorySample] {
        model.historyRawSamples.filter {
            rawFilter.includes(streamID: $0.streamID, streamsByID: streamsByID)
        }
    }

    private var availableRawKinds: [RateWindowKind] {
        [.short, .weekly, .monthly, .other].filter { kind in
            model.historyStreams.contains { $0.kind == kind }
        }
    }

    private var availableRawStreamNames: [String] {
        Array(Set(model.historyStreams.map(\.displayName))).sorted()
    }

    private var chartXAxisDates: [Date] {
        guard let first = visiblePoints.first?.observedAt,
              let last = visiblePoints.last?.observedAt
        else { return [] }
        let duration = last.timeIntervalSince(first)
        guard duration > 0 else { return [first] }
        return (0...5).map { first.addingTimeInterval(duration * Double($0) / 5) }
    }

    private var chartYDomain: ClosedRange<Double> {
        HistoryChartScale.domain(
            values: visiblePoints.map(\.remainingPercent),
            focused: focusesYAxis
        )
    }

    private var selectedPoints: [HistoryPoint] {
        guard let selectedDate else { return [] }
        return Dictionary(grouping: visiblePoints, by: \.streamID).values.compactMap { points in
            points.min {
                abs($0.observedAt.timeIntervalSince(selectedDate))
                    < abs($1.observedAt.timeIntervalSince(selectedDate))
            }
        }
        .sorted { streamName($0.streamID) < streamName($1.streamID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            coverageBar
            Divider()
            content
            if let error = model.historyErrorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(18)
        .frame(minWidth: 820, minHeight: 520)
        .task(id: LoadRequest(
            range: range.rawValue,
            revision: model.historyRevision,
            accountKey: model.currentHistoryAccountKey
        )) {
            await model.loadHistory(range: range)
        }
        .onChange(of: model.historyStreams.map(\.id), initial: true) { _, ids in
            let available = Set(ids)
            if visibleStreamIDs.isEmpty || !visibleStreamIDs.isSubset(of: available) {
                visibleStreamIDs = available
            }
            if !available.isEmpty {
                switch rawFilter {
                case .all:
                    break
                case .kind(let kind) where availableRawKinds.contains(kind):
                    break
                case .streamName(let name) where availableRawStreamNames.contains(name):
                    break
                default:
                    rawFilter = .all
                }
            }
        }
        .onChange(of: model.historyNavigationRevision, initial: true) { _, _ in
            dataKind = model.requestedHistoryDataKind
            if dataKind == .credits && section == .resets { section = .trend }
        }
        .onAppear {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("额度历史")
                    .font(.title2.weight(.semibold))
                Text("逐次保存成功刷新 · 重置时间按相邻原始样本确认")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("数据", selection: $dataKind) {
                ForEach(HistoryDataKind.allCases) { value in
                    Text(value.label).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            .onChange(of: dataKind) { _, value in
                if value == .credits && section == .resets { section = .trend }
                selectedDate = nil
                selectedCreditsDate = nil
            }
            Picker("时间范围", selection: $range) {
                ForEach(HistoryRange.allCases) { value in
                    Text(value.label).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 300)
        }
    }

    private var coverageBar: some View {
        let coverage = dataKind == .windows ? model.historyCoverage : model.creditsHistoryCoverage
        return HStack(spacing: 12) {
            Picker("内容", selection: $section) {
                ForEach(dataKind == .windows ? HistorySection.allCases : [.trend, .raw]) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: dataKind == .windows ? 300 : 210)

            Label("\(coverage.snapshotCount) 次成功刷新", systemImage: "arrow.clockwise")
            Label(
                "\(coverage.sampleCount) 条\(dataKind == .windows ? "窗口" : "Credits")记录",
                systemImage: "list.bullet.rectangle"
            )
            if coverage.snapshotCount > 1 {
                Label(
                    "最长间隔 \(Self.durationText(coverage.maximumGap))",
                    systemImage: "timer"
                )
                .help("刷新失败、电脑休眠或应用未运行都会形成记录间隔")
            }
            Spacer()
            if section == .trend
                && (dataKind == .windows ? model.historyChartIsSampled : model.creditsHistoryChartIsSampled) {
                Text("趋势已抽样 · 原始记录完整")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var content: some View {
        if model.currentHistoryAccountKey == nil {
            ContentUnavailableView(
                "暂无账号数据",
                systemImage: "person.crop.circle.badge.questionmark",
                description: Text("成功读取一次 Codex 额度后即可查看历史。")
            )
        } else if model.isLoadingHistory
                    && (dataKind == .windows ? model.historyPoints.isEmpty : model.creditsHistoryPoints.isEmpty) {
            ProgressView("正在读取历史…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if dataKind == .credits {
            switch section {
            case .trend: creditsTrendContent
            case .raw: creditsRawContent
            case .resets: creditsTrendContent
            }
        } else {
            switch section {
            case .trend: trendContent
            case .resets: resetContent
            case .raw: rawContent
            }
        }
    }

    @ViewBuilder
    private var trendContent: some View {
        if model.historyPoints.isEmpty {
            emptyHistory
        } else {
            chart
            selectionSummary
        }
    }

    private var chart: some View {
        Chart {
            ForEach(visiblePoints) { point in
                LineMark(
                    x: .value("时间", point.observedAt),
                    y: .value("剩余", point.remainingPercent),
                    series: .value("配额", streamName(point.streamID))
                )
                .foregroundStyle(by: .value("配额", streamName(point.streamID)))
                .interpolationMethod(.stepEnd)
            }
            if visiblePoints.count <= 1_500 {
                ForEach(visiblePoints) { point in
                    PointMark(
                        x: .value("原始记录时间", point.observedAt),
                        y: .value("原始剩余", point.remainingPercent)
                    )
                    .foregroundStyle(by: .value("配额", streamName(point.streamID)))
                    .symbolSize(10)
                    .opacity(0.45)
                }
            }
            ForEach(model.historyResetObservations) { observation in
                RectangleMark(
                    xStart: .value("观察开始", observation.intervalStart),
                    xEnd: .value("观察结束", observation.intervalEnd),
                    yStart: .value("下限", chartYDomain.lowerBound),
                    yEnd: .value("上限", chartYDomain.upperBound)
                )
                .foregroundStyle(.green.opacity(0.07))
                RuleMark(x: .value(
                    "重置标记",
                    observation.scheduledTimeFallsInsideInterval
                        ? observation.scheduledAt
                        : observation.intervalEnd
                ))
                .foregroundStyle(.green.opacity(0.65))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let selectedDate {
                RuleMark(x: .value("选择", selectedDate))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                ForEach(selectedPoints) { point in
                    PointMark(
                        x: .value("选中时间", point.observedAt),
                        y: .value("选中额度", point.remainingPercent)
                    )
                    .foregroundStyle(by: .value("配额", streamName(point.streamID)))
                    .symbolSize(45)
                }
            }
        }
        .chartYScale(domain: chartYDomain)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.22))
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text("\(Int(number.rounded()))%")
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(preset: .aligned, values: chartXAxisDates) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.14))
                AxisValueLabel(format: range == .day
                    ? .dateTime.hour().minute()
                    : .dateTime.month().day().hour())
            }
        }
        .chartYAxisLabel("剩余百分比", position: .leading, alignment: .center)
        .chartXAxisLabel("时间", position: .bottom, alignment: .center)
        .chartXSelection(value: $selectedDate)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let selectedDate,
                   let xPosition = proxy.position(forX: selectedDate),
                   let plotFrame = proxy.plotFrame {
                    let plot = geometry[plotFrame]
                    let anchorX = plot.minX + xPosition
                    let tooltipWidth: CGFloat = 260
                    let spacing: CGFloat = 10
                    let tooltipX = anchorX < plot.midX
                        ? min(plot.maxX - tooltipWidth / 2, anchorX + spacing + tooltipWidth / 2)
                        : max(plot.minX + tooltipWidth / 2, anchorX - spacing - tooltipWidth / 2)

                    selectionTooltip
                        .frame(width: tooltipWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .position(x: tooltipX, y: plot.minY + 42)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(minHeight: 300)
        .help("移动指针查看最接近该时刻的原始记录")
        .safeAreaInset(edge: .top, alignment: .trailing) {
            HStack(spacing: 8) {
                Toggle(isOn: $focusesYAxis) {
                    Label("聚焦变化", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .toggleStyle(.button)
                Menu {
                    ForEach(model.historyStreams) { stream in
                        Button {
                            if visibleStreamIDs.contains(stream.id) {
                                visibleStreamIDs.remove(stream.id)
                            } else {
                                visibleStreamIDs.insert(stream.id)
                            }
                        } label: {
                            Label(
                                stream.displayName,
                                systemImage: visibleStreamIDs.contains(stream.id) ? "checkmark" : "circle"
                            )
                        }
                    }
                } label: {
                    Label("窗口", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            .controlSize(.small)
        }
    }

    private var selectionTooltip: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(selectedDate ?? .now, format: .dateTime.month().day().hour().minute().second())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            ForEach(selectedPoints) { point in
                Text("\(streamName(point.streamID))  \(QuotaSnapshot.format(percent: point.remainingPercent))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .shadow(radius: 2, y: 1)
    }

    @ViewBuilder
    private var selectionSummary: some View {
        if selectedPoints.isEmpty {
            HStack {
                Text("每个小圆点代表一条原始刷新记录；移动指针可查看具体数值。")
                Spacer()
                Text("绿色区间表示相邻两次刷新之间观察到重置或额度回升。")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 14) {
                Text(selectedDate ?? .now, format: .dateTime.month().day().hour().minute().second())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                ForEach(selectedPoints) { point in
                    Text("\(streamName(point.streamID)) \(QuotaSnapshot.format(percent: point.remainingPercent))%")
                        .font(.caption.weight(.medium).monospacedDigit())
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private var creditsNumericPoints: [CreditsHistoryPoint] {
        model.creditsHistoryPoints.filter { $0.numericBalance != nil }
    }

    private var selectedCreditsPoint: CreditsHistoryPoint? {
        guard let selectedCreditsDate else { return nil }
        return creditsNumericPoints.min {
            abs($0.observedAt.timeIntervalSince(selectedCreditsDate))
                < abs($1.observedAt.timeIntervalSince(selectedCreditsDate))
        }
    }

    private var creditsChartXAxisDates: [Date] {
        guard let first = creditsNumericPoints.first?.observedAt,
              let last = creditsNumericPoints.last?.observedAt
        else { return [] }
        let duration = last.timeIntervalSince(first)
        guard duration > 0 else { return [first] }
        return (0...5).map { first.addingTimeInterval(duration * Double($0) / 5) }
    }

    @ViewBuilder
    private var creditsTrendContent: some View {
        if creditsNumericPoints.isEmpty {
            ContentUnavailableView(
                "暂无 Credits 数值历史",
                systemImage: "chart.xyaxis.line",
                description: Text("只有服务端返回具体 balance 后才能绘制趋势；Available 和 Unlimited 仍会保留在原始记录中。")
            )
        } else {
            Chart {
                ForEach(creditsNumericPoints) { point in
                    if let balance = point.numericBalance {
                        LineMark(
                            x: .value("时间", point.observedAt),
                            y: .value("Credits", balance)
                        )
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(.tint)
                    }
                }
                if let point = selectedCreditsPoint, let balance = point.numericBalance {
                    RuleMark(x: .value("选择", point.observedAt))
                        .foregroundStyle(.secondary)
                    PointMark(
                        x: .value("选中时间", point.observedAt),
                        y: .value("选中 Credits", balance)
                    )
                    .symbolSize(45)
                    .foregroundStyle(.tint)
                }
            }
            .chartYScale(domain: Self.creditsDomain(creditsNumericPoints.compactMap(\.numericBalance)))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.22))
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(QuotaSnapshot.format(percent: number))
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(preset: .aligned, values: creditsChartXAxisDates) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.14))
                    AxisValueLabel(format: range == .day
                        ? .dateTime.hour().minute()
                        : .dateTime.month().day().hour())
                }
            }
            .chartYAxisLabel("Credits", position: .leading, alignment: .center)
            .chartXAxisLabel("时间", position: .bottom, alignment: .center)
            .chartXSelection(value: $selectedCreditsDate)
            .frame(minHeight: 340)
            .help("移动指针查看最接近该时刻的 Credits balance")
            if let point = selectedCreditsPoint, let balance = point.numericBalance {
                HStack(spacing: 12) {
                    Text(Self.timestampFormatter.string(from: point.observedAt))
                        .foregroundStyle(.secondary)
                    Text("\(QuotaSnapshot.format(percent: balance)) Credits")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Spacer()
                    Text("数值来自服务端 Credits.balance，不代表特定货币")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            } else {
                Text("移动指针查看具体数值；图表最多绘制 1,500 个点，原始记录不会抽样。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var creditsChanges: [Int64: Double] {
        let chronological = model.creditsHistoryRawSamples.reversed()
        var previous: Double?
        var changes: [Int64: Double] = [:]
        for sample in chronological {
            if let current = sample.numericBalance {
                if let previous { changes[sample.id] = current - previous }
                previous = current
            }
        }
        return changes
    }

    @ViewBuilder
    private var creditsRawContent: some View {
        if model.creditsHistoryRawSamples.isEmpty {
            ContentUnavailableView(
                "暂无 Credits 历史",
                systemImage: "clock",
                description: Text("新版本会在每次实时刷新成功并收到 Credits 状态时记录。")
            )
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("记录保留服务端返回的 Credits 状态；差值只表示相邻观测变化，不推断为消费或充值。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Table(model.creditsHistoryRawSamples) {
                    TableColumn("记录时间") { sample in
                        Text(Self.timestampFormatter.string(from: sample.observedAt)).monospacedDigit()
                    }
                    .width(min: 150, ideal: 170)
                    TableColumn("Balance") { sample in
                        Text(Self.creditsDisplayText(sample)).monospacedDigit()
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("变化") { sample in
                        if let change = creditsChanges[sample.id] {
                            Text(Self.signedCreditsChange(change)).monospacedDigit()
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                    .width(100)
                    TableColumn("状态") { sample in
                        Text(sample.unlimited ? "Unlimited" : (sample.hasCredits ? "Available" : "—"))
                    }
                    .width(100)
                }
                .frame(minHeight: 320)
                HStack {
                    Text("已载入 \(model.creditsHistoryRawSamples.count) / \(model.creditsHistoryCoverage.sampleCount) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.creditsHistoryRawHasMore {
                        Button {
                            isLoadingMoreCreditsRaw = true
                            Task {
                                await model.loadMoreRawCreditsHistory(range: range)
                                isLoadingMoreCreditsRaw = false
                            }
                        } label: {
                            if isLoadingMoreCreditsRaw {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("加载更早记录")
                            }
                        }
                        .disabled(isLoadingMoreCreditsRaw)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var resetContent: some View {
        if model.historyResetObservations.isEmpty {
            ContentUnavailableView(
                "尚未观察到重置",
                systemImage: "arrow.counterclockwise.circle",
                description: Text("只有相邻原始记录出现额度回升，或重置周期发生窗口量级的切换，才会记录事件。滚动的预计重置时间不会被误判。")
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.historyResetObservations) { observation in
                        resetCard(observation)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func resetCard(_ observation: ResetObservation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(observation.reason.displayName, systemImage: "arrow.counterclockwise.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text(streamName(observation.streamID))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("观察精度约 \(Self.durationText(observation.observationPrecision))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(QuotaSnapshot.format(percent: observation.previousRemainingPercent) + "%")
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                Text(QuotaSnapshot.format(percent: observation.currentRemainingPercent) + "%")
                    .fontWeight(.semibold)
            }
            .font(.title3.monospacedDigit())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Text("发生区间").foregroundStyle(.secondary)
                    Text("\(Self.timestampFormatter.string(from: observation.intervalStart)) ～ \(Self.timestampFormatter.string(from: observation.intervalEnd))")
                }
                GridRow {
                    Text(observation.scheduledTimeFallsInsideInterval ? "官方计划时间" : "此前计划时间")
                        .foregroundStyle(.secondary)
                    Text(Self.timestampFormatter.string(from: observation.scheduledAt))
                }
            }
            .font(.caption)
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var rawContent: some View {
        if model.historyRawSamples.isEmpty {
            emptyHistory
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("每一行都是一次成功刷新中的一个额度窗口；同一记录时间出现多行是正常的。失败、休眠和应用未运行期间没有额度样本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Picker("筛选", selection: $rawFilter) {
                        Text("全部窗口").tag(RawHistoryFilter.all)
                        Section("按周期") {
                            ForEach(availableRawKinds, id: \.self) { kind in
                                Text(Self.rawKindFilterName(kind)).tag(RawHistoryFilter.kind(kind))
                            }
                        }
                        Section("按具体额度") {
                            ForEach(availableRawStreamNames, id: \.self) { name in
                                Text(name).tag(RawHistoryFilter.streamName(name))
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 280, alignment: .leading)
                    if rawFilter != .all {
                        Button("清除筛选") { rawFilter = .all }
                            .buttonStyle(.link)
                    }
                    Spacer()
                    Text("显示 \(filteredRawSamples.count) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Table(filteredRawSamples) {
                    TableColumn("记录时间") { sample in
                        Text(Self.timestampFormatter.string(from: sample.observedAt))
                            .monospacedDigit()
                    }
                    .width(min: 130, ideal: 145)
                    TableColumn("额度窗口") { sample in
                        Text(streamName(sample.streamID))
                    }
                    .width(min: 160, ideal: 220)
                    TableColumn("剩余") { sample in
                        Text(QuotaSnapshot.format(percent: sample.remainingPercent) + "%")
                            .monospacedDigit()
                    }
                    .width(70)
                    TableColumn("已用") { sample in
                        Text(QuotaSnapshot.format(percent: sample.usedPercent) + "%")
                            .monospacedDigit()
                    }
                    .width(70)
                    TableColumn("服务端重置时间") { sample in
                        Text(Self.timestampFormatter.string(from: sample.resetsAt))
                            .monospacedDigit()
                    }
                    .width(min: 130, ideal: 145)
                }
                .frame(minHeight: 300)
                HStack {
                    Text(rawFilter == .all
                        ? "已载入 \(model.historyRawSamples.count) / \(model.historyCoverage.sampleCount) 条"
                        : "当前已载入范围显示 \(filteredRawSamples.count) 条 · 共载入 \(model.historyRawSamples.count) / \(model.historyCoverage.sampleCount) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.historyRawHasMore {
                        Button {
                            isLoadingMoreRaw = true
                            Task {
                                await model.loadMoreRawHistory(range: range)
                                isLoadingMoreRaw = false
                            }
                        } label: {
                            if isLoadingMoreRaw {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("加载更早记录")
                            }
                        }
                        .disabled(isLoadingMoreRaw)
                    }
                }
            }
        }
    }

    private var emptyHistory: some View {
        ContentUnavailableView(
            "暂无历史记录",
            systemImage: "chart.xyaxis.line",
            description: Text("应用会在每次实时刷新成功后自动记录。")
        )
    }

    private func streamName(_ streamID: String) -> String {
        streamNames[streamID] ?? streamID
    }

    private static func rawKindFilterName(_ kind: RateWindowKind) -> String {
        switch kind {
        case .short: return "全部短周期窗口"
        case .weekly: return "全部周窗口"
        case .monthly: return "全部月窗口"
        case .other: return "全部其他周期窗口"
        }
    }

    private static func creditsDomain(_ values: [Double]) -> ClosedRange<Double> {
        guard let minimum = values.min(), let maximum = values.max() else { return 0...1 }
        let span = max(1, maximum - minimum)
        let lower = max(0, floor(minimum - span * 0.08))
        let upper = max(lower + 1, ceil(maximum + span * 0.08))
        return lower...upper
    }

    private static func creditsDisplayText(_ sample: CreditsHistoryPoint) -> String {
        if sample.unlimited { return "Unlimited" }
        if let value = sample.numericBalance {
            return "\(QuotaSnapshot.format(percent: value)) Credits"
        }
        return sample.hasCredits ? "Available" : "—"
    }

    private static func signedCreditsChange(_ value: Double) -> String {
        let text = QuotaSnapshot.format(percent: abs(value))
        if value > 0 { return "+\(text)" }
        if value < 0 { return "−\(text)" }
        return "0"
    }

    private static func durationText(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded()))
        if seconds < 90 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        if minutes < 90 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return remainingMinutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainingMinutes) 分"
    }
}
