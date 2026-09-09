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
    @State private var range: HistoryRange = .week
    @State private var dataKind: HistoryDataKind = .windows
    @State private var section: HistorySection = .trend
    @State private var visibleStreamIDs: Set<String> = []
    @State private var selectedDate: Date?
    @State private var focusesYAxis = true
    @State private var isLoadingMoreRaw = false
    @State private var isLoadingMoreCreditsRaw = false
    @State private var selectedCreditsDate: Date?

    private struct LoadRequest: Hashable {
        let range: String
        let revision: Int
        let accountKey: String?
    }

    private struct StreamAvailability: Equatable {
        let accountKey: String?
        let ids: [String]
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm:ss"
        return formatter
    }()

    /// 历史流按展示顺序排列：周窗口（主额度）→ 月 → 短周期 → 其他。
    private var orderedStreams: [HistoryStream] {
        model.historyStreams.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind.displayOrder < rhs.kind.displayOrder
            }
            if lhs.windowMinutes != rhs.windowMinutes {
                return lhs.windowMinutes > rhs.windowMinutes
            }
            return lhs.id < rhs.id
        }
    }

    private var visiblePoints: [HistoryPoint] {
        model.historyPoints.filter { visibleStreamIDs.contains($0.streamID) }
    }

    /// 按 streamID 预分组（点按时间升序），供悬停时二分查找最近点。
    private func grouped(_ points: [HistoryPoint]) -> [String: [HistoryPoint]] {
        Dictionary(grouping: points, by: \.streamID)
    }

    /// 升序点列中二分查找距 date 最近的点，避免每帧线性扫描。
    private func closestPoint(in points: [HistoryPoint], to date: Date) -> HistoryPoint? {
        guard !points.isEmpty else { return nil }
        let target = date.timeIntervalSince1970
        var low = 0
        var high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].observedAt.timeIntervalSince1970 < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return points[0] }
        if low == points.count { return points[points.count - 1] }
        let before = points[low - 1]
        let after = points[low]
        return abs(before.observedAt.timeIntervalSince1970 - target)
            <= abs(after.observedAt.timeIntervalSince1970 - target) ? before : after
    }

    private func closestCreditsPoint(in points: [CreditsHistoryPoint], to date: Date) -> CreditsHistoryPoint? {
        guard !points.isEmpty else { return nil }
        let target = date.timeIntervalSince1970
        var low = 0
        var high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].observedAt.timeIntervalSince1970 < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return points[0] }
        if low == points.count { return points[points.count - 1] }
        let before = points[low - 1]
        let after = points[low]
        return abs(before.observedAt.timeIntervalSince1970 - target)
            <= abs(after.observedAt.timeIntervalSince1970 - target) ? before : after
    }

    private var streamsByID: [String: HistoryStream] {
        Dictionary(uniqueKeysWithValues: model.historyStreams.map { ($0.id, $0) })
    }

    private var streamNames: [String: String] {
        streamsByID.mapValues(\.displayName)
    }

    /// 原始记录按与趋势图相同的多选窗口集合筛选。
    private var filteredRawSamples: [RawHistorySample] {
        model.historyRawSamples.filter { visibleStreamIDs.contains($0.streamID) }
    }

    private var filteredResetObservations: [ResetObservation] {
        model.historyResetObservations.filter { visibleStreamIDs.contains($0.streamID) }
    }

    // X 轴紧凑刻度：按实际数据首末时间等分，标签用数字格式避免中文过长重叠，
    // 首/尾刻度左右锚定不溢出。
    private static let axisHourFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let axisDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    private func axisTicks(first: Date?, last: Date?, count: Int = 6) -> [Date] {
        guard let first, let last else { return [] }
        let span = last.timeIntervalSince(first)
        guard span > 60 else { return [first] }
        return (0...count - 1).map { first.addingTimeInterval(span * Double($0) / Double(count - 1)) }
    }

    private func axisLabelText(_ date: Date, span: TimeInterval) -> some View {
        Text(span >= 36 * 3600
             ? Self.axisDayFormatter.string(from: date)
             : Self.axisHourFormatter.string(from: date))
            .font(.system(size: 10))
            .monospacedDigit()
    }

    private func chartXAxisDates(for points: [HistoryPoint]) -> [Date] {
        axisTicks(first: points.first?.observedAt, last: points.last?.observedAt)
    }

    private func chartYDomain(for points: [HistoryPoint]) -> ClosedRange<Double> {
        HistoryChartScale.domain(
            values: points.map(\.remainingPercent),
            focused: focusesYAxis
        )
    }

    private func selectedPoints(
        in groups: [String: [HistoryPoint]],
        names: [String: String]
    ) -> [HistoryPoint] {
        guard let selectedDate else { return [] }
        return groups.compactMap { _, points in closestPoint(in: points, to: selectedDate) }
            .sorted { (names[$0.streamID] ?? $0.streamID) < (names[$1.streamID] ?? $1.streamID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 头部完全固定：工具栏、页签、筛选行不随页签内容变化。
            toolbar
            sectionTabs
            Divider()
            // 筛选胶囊行固定在内容区上方：趋势/重置事件/原始记录三个页签
            // 共用同一行、同一位置，切换页签时不再上下跳动。
            if dataKind == .windows {
                streamLegend(showsFocusToggle: section == .trend)
            }
            // 弹性主体：吸收所有页签内容差异，头部和底部状态栏位置纹丝不动，
            // 窗口尺寸也不随页签变化。
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            statusBar
        }
        .padding(14)
        .focusEffectDisabled()
        .background(NativeFocusRingSuppression())
        // 紧凑窗口保留固定头尾，图表随可用空间伸缩；仍可手动拉大。
        .frame(minWidth: 700, minHeight: 480)
        .task(id: LoadRequest(
            range: range.rawValue,
            revision: model.historyRevision,
            accountKey: model.currentHistoryAccountKey
        )) {
            await model.loadHistory(range: range)
        }
        .onChange(of: StreamAvailability(
            accountKey: model.currentHistoryAccountKey,
            ids: model.historyStreams.map(\.id)
        ), initial: true) { oldValue, newValue in
            // 切换账号时默认显示新账号的全部窗口；同一账号新增桶时自动纳入，
            // 已消失的桶则移除。用户主动隐藏的既有桶保持隐藏。
            let available = Set(newValue.ids)
            if oldValue.accountKey != newValue.accountKey || visibleStreamIDs.isEmpty {
                visibleStreamIDs = available
            } else {
                let newlyAvailable = available.subtracting(oldValue.ids)
                visibleStreamIDs.formIntersection(available)
                visibleStreamIDs.formUnion(newlyAvailable)
                if visibleStreamIDs.isEmpty { visibleStreamIDs = available }
            }
        }
        .onChange(of: model.historyNavigationRevision, initial: true) { _, _ in
            dataKind = model.requestedHistoryDataKind
            if dataKind == .credits && section == .resets { section = .trend }
        }
        .onAppear {
            NSApplication.shared.activate(ignoringOtherApps: true)
            // 窗口打开时不把控件设为默认第一响应者，避免出现粗焦点框；
            // 需要键盘操作时 Tab 仍可按系统方式循环聚焦控件。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NSApplication.shared.keyWindow?.makeFirstResponder(nil)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("额度历史")
                    .font(.title2.weight(.semibold))
                Text("逐次记录 · 重置按观测区间确认")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("逐次保存成功刷新；重置时间按相邻原始样本确认。")
            }
            Spacer()
            Picker("数据", selection: $dataKind) {
                ForEach(HistoryDataKind.allCases) { value in
                    Text(value.label).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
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
            .labelsHidden()
            .frame(width: 250)
        }
    }

    /// 页签切换行：靠左对齐，无多余标签。
    private var sectionTabs: some View {
        Picker("", selection: $section) {
            ForEach(dataKind == .windows ? HistorySection.allCases : [.trend, .raw]) { item in
                Text(item.label).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: dataKind == .windows ? 240 : 180)
    }

    /// 底部状态栏：次要统计信息与页签相关操作统一放这里，带淡色背景，
    /// 图标使用区分色，避免整行灰扑扑一片。
    private var statusBar: some View {
        let coverage = dataKind == .windows ? model.historyCoverage : model.creditsHistoryCoverage
        return HStack(spacing: 14) {
            if let error = model.historyErrorMessage {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error).foregroundStyle(.orange)
                }
            } else {
                statusItem("arrow.clockwise", "\(coverage.snapshotCount) 次刷新", tint: .blue)
                statusItem("list.bullet.rectangle", "\(coverage.sampleCount) 条\(dataKind == .windows ? "窗口" : "Credits")记录", tint: .teal)
                if coverage.snapshotCount > 1 {
                    statusItem("timer", "最长间隔 \(Self.durationText(coverage.maximumGap))", tint: .orange)
                        .help("刷新失败、电脑休眠或应用未运行都会形成记录间隔")
                }
            }
            Spacer(minLength: 8)
            statusBarTrailing
        }
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func statusItem(_ icon: String, _ text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusBarTrailing: some View {
        switch section {
        case .trend:
            if dataKind == .windows ? model.historyChartIsSampled : model.creditsHistoryChartIsSampled {
                Text("趋势已抽样 · 原始记录完整")
                    .foregroundStyle(.orange)
            }
        case .resets:
            EmptyView()
        case .raw:
            if dataKind == .windows {
                Text("显示 \(filteredRawSamples.count) 条 · 已载入 \(model.historyRawSamples.count)/\(model.historyCoverage.sampleCount)")
                    .foregroundStyle(.secondary)
                if model.historyRawHasMore {
                    loadMoreButton(windows: true)
                }
            } else {
                Text("已载入 \(model.creditsHistoryRawSamples.count)/\(model.creditsHistoryCoverage.sampleCount) 条")
                    .foregroundStyle(.secondary)
                if model.creditsHistoryRawHasMore {
                    loadMoreButton(windows: false)
                }
            }
        }
    }

    private func loadMoreButton(windows: Bool) -> some View {
        let isLoading = windows ? isLoadingMoreRaw : isLoadingMoreCreditsRaw
        return Button {
            if windows {
                isLoadingMoreRaw = true
                Task {
                    await model.loadMoreRawHistory(range: range)
                    isLoadingMoreRaw = false
                }
            } else {
                isLoadingMoreCreditsRaw = true
                Task {
                    await model.loadMoreRawCreditsHistory(range: range)
                    isLoadingMoreCreditsRaw = false
                }
            }
        } label: {
            if isLoading {
                ProgressView().controlSize(.small)
            } else {
                Text("加载更早记录")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isLoading)
    }

    /// 三个页签统一的页签头行：固定高度，保证切换页签时下方主体起始位置纹丝不动。
    @ViewBuilder
    private func sectionHeaderLine(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            // 每帧只过滤、分组、建名称映射一次，供图表、坐标轴、选中点复用，
            // 避免鼠标移动时重复全量计算（streamName 在 Chart 闭包里被调用上千次）。
            let points = visiblePoints
            let groups = grouped(points)
            let names = streamNames
            VStack(spacing: 8) {
                sectionHeaderLine("双击图例只看该窗口，单击切换显示；绿色区间为观察到的重置或额度回升。")
                // 悬停信息在图表下方：常驻固定高度（不跳动）、在图外（不遮挡折线）。
                chart(points: points, groups: groups, names: names)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                hoverInfoBar(groups: groups, names: names)
            }
        }
    }

    /// 图表上方的悬停信息栏：未悬停显示提示；悬停显示时间与各窗口剩余额度，
    /// 圆点和数值使用对应折线的颜色。
    private func hoverInfoBar(groups: [String: [HistoryPoint]], names: [String: String]) -> some View {
        let highlights = selectedPoints(in: groups, names: names)
        return HStack(spacing: 14) {
            if highlights.isEmpty {
                Text("移动指针查看该时刻各窗口剩余额度；绿色区间为观察到的重置或额度回升。")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                Text(selectedDate ?? .now, format: .dateTime.month().day().hour().minute().second())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                ForEach(highlights) { point in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(streamColor(point.streamID))
                            .frame(width: 7, height: 7)
                        Text(names[point.streamID] ?? point.streamID)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("\(QuotaSnapshot.format(percent: point.remainingPercent))%")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(streamColor(point.streamID))
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(height: 30)
        .padding(.horizontal, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    /// 折线调色板：与 chartForegroundStyleScale 使用同一套颜色，
    /// 保证图例胶囊圆点和折线颜色严格一致。
    private static let streamPalette: [Color] = [
        .blue, .green, .orange, .purple, .pink, .teal, .indigo, .brown, .cyan, .mint
    ]

    private func streamColor(_ streamID: String) -> Color {
        guard let index = orderedStreams.firstIndex(where: { $0.id == streamID }) else {
            return .accentColor
        }
        return Self.streamPalette[index % Self.streamPalette.count]
    }

    /// 窗口多选胶囊行：趋势/重置事件/原始记录三个页签共享同一组筛选状态。
    private func streamLegend(showsFocusToggle: Bool = false) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(orderedStreams) { stream in
                        let isVisible = visibleStreamIDs.contains(stream.id)
                        let isSolo = visibleStreamIDs == [stream.id]
                        // 经典图表图例交互：单击切换显示/隐藏；双击只看这一条
                        //（已是唯一条目时再双击恢复全部）。
                        HStack(spacing: 5) {
                            Circle()
                                .fill(isVisible ? streamColor(stream.id) : Color.secondary.opacity(0.4))
                                .frame(width: 7, height: 7)
                            Text(stream.displayName)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                        .foregroundStyle(isVisible ? Color.primary : Color.secondary)
                        .opacity(isVisible ? 1 : 0.55)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(isVisible ? 0.06 : 0.02)))
                        .overlay(
                            Capsule().stroke(
                                isSolo ? streamColor(stream.id).opacity(0.7) : Color.primary.opacity(isVisible ? 0.14 : 0.08),
                                lineWidth: isSolo ? 1.2 : 0.5
                            )
                        )
                        .contentShape(Capsule())
                        .help("单击显示/隐藏；双击只看这一条（再双击恢复全部）")
                        .gesture(
                            TapGesture(count: 2).onEnded {
                                visibleStreamIDs = isSolo ? Set(orderedStreams.map(\.id)) : [stream.id]
                            }
                            .exclusively(before: TapGesture().onEnded {
                                if isVisible {
                                    guard visibleStreamIDs.count > 1 else { return }
                                    visibleStreamIDs.remove(stream.id)
                                } else {
                                    visibleStreamIDs.insert(stream.id)
                                }
                            })
                        )
                    }
                }
                .padding(.horizontal, 2)
            }
            if showsFocusToggle {
                Button {
                    focusesYAxis.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                        Text("聚焦变化")
                            .font(.caption2)
                    }
                    .foregroundStyle(focusesYAxis ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(focusesYAxis ? 0.06 : 0.02)))
                    .overlay(
                        Capsule().stroke(Color.primary.opacity(focusesYAxis ? 0.14 : 0.08), lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .help("开启时纵轴按当前数据范围聚焦，便于观察小幅波动；关闭时固定显示 0–100%")
            }
        }
        .frame(height: 24)
    }

    private func chart(
        points: [HistoryPoint],
        groups: [String: [HistoryPoint]],
        names: [String: String]
    ) -> some View {
        let yDomain = chartYDomain(for: points)
        let highlights = selectedPoints(in: groups, names: names)
        let name: (String) -> String = { names[$0] ?? $0 }
        let ticks = chartXAxisDates(for: points)
        return Chart {
            ForEach(points) { point in
                LineMark(
                    x: .value("时间", point.observedAt),
                    y: .value("剩余", point.remainingPercent),
                    series: .value("配额", name(point.streamID))
                )
                .foregroundStyle(by: .value("配额", name(point.streamID)))
                .interpolationMethod(.stepEnd)
            }
            if points.count <= 1_500 {
                ForEach(points) { point in
                    PointMark(
                        x: .value("原始记录时间", point.observedAt),
                        y: .value("原始剩余", point.remainingPercent)
                    )
                    .foregroundStyle(by: .value("配额", name(point.streamID)))
                    .symbolSize(10)
                    .opacity(0.45)
                }
            }
            ForEach(model.historyResetObservations.filter { visibleStreamIDs.contains($0.streamID) }) { observation in
                RectangleMark(
                    xStart: .value("观察开始", observation.intervalStart),
                    xEnd: .value("观察结束", observation.intervalEnd),
                    yStart: .value("下限", yDomain.lowerBound),
                    yEnd: .value("上限", yDomain.upperBound)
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
            // 注意：悬停竖线和高亮点不放在 Chart 内容里——否则鼠标每移动一帧，
            // Swift Charts 都要带着全部折线重新布局；放在 chartOverlay 覆盖层后，
            // 主图表内容与选中状态无关，可被缓存跳过，覆盖层只有 1 根线和几个圆点。
        }
        .chartYScale(domain: yDomain)
        // 隐藏 Charts 自动图例：下方彩色胶囊是可点击的显隐开关，保留它即可。
        .chartLegend(.hidden)
        .chartForegroundStyleScale(
            domain: orderedStreams.map(\.displayName),
            range: orderedStreams.map { streamColor($0.id) }
        )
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
            if ticks.count == 6 {
                let span = ticks[5].timeIntervalSince(ticks[0])
                AxisMarks(preset: .aligned, values: Array(ticks[1...4])) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.14))
                    if let date = value.as(Date.self) {
                        AxisValueLabel { axisLabelText(date, span: span) }
                    }
                }
                AxisMarks(values: [ticks[0]]) { value in
                    if let date = value.as(Date.self) {
                        AxisValueLabel(anchor: .topLeading) { axisLabelText(date, span: span) }
                    }
                }
                AxisMarks(values: [ticks[5]]) { value in
                    if let date = value.as(Date.self) {
                        AxisValueLabel(anchor: .topTrailing) { axisLabelText(date, span: span) }
                    }
                }
            }
        }
        .chartYAxisLabel("剩余百分比", position: .leading, alignment: .center)
        .chartXAxisLabel("时间", position: .bottom, alignment: .center)
        .chartXSelection(value: $selectedDate)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let selectedDate,
                   let plot = proxy.plotFrame.map({ geometry[$0] }),
                   let x = proxy.position(forX: selectedDate) {
                    let lineX = plot.minX + x
                    Rectangle()
                        .fill(Color.secondary)
                        .frame(width: 1, height: plot.height)
                        .position(x: lineX, y: plot.midY)
                    ForEach(highlights) { point in
                        if let px = proxy.position(forX: point.observedAt),
                           let py = proxy.position(forY: point.remainingPercent) {
                            Circle()
                                .fill(streamColor(point.streamID))
                                .frame(width: 9, height: 9)
                                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                .position(x: plot.minX + px, y: plot.minY + py)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .frame(minHeight: 220)
        .help("移动指针查看最接近该时刻的原始记录")
    }



    private var creditsNumericPoints: [CreditsHistoryPoint] {
        model.creditsHistoryPoints.filter { $0.numericBalance != nil }
    }

    @ViewBuilder
    private var creditsTrendContent: some View {
        // 每帧只过滤一次数值点；选中点用二分查找，避免鼠标移动时线性扫描。
        let points = creditsNumericPoints
        VStack(spacing: 8) {
            sectionHeaderLine("数值来自服务端 Credits.balance，不代表特定货币；移动指针查看数值。")
            if points.isEmpty {
                ContentUnavailableView(
                    "暂无 Credits 数值历史",
                    systemImage: "chart.xyaxis.line",
                    description: Text("只有服务端返回具体 balance 后才能绘制趋势；Available 和 Unlimited 仍会保留在原始记录中。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let selected = selectedCreditsDate.flatMap { closestCreditsPoint(in: points, to: $0) }
                let ticks = axisTicks(first: points.first?.observedAt, last: points.last?.observedAt)
                // 悬停竖线和高亮点放在覆盖层：主图内容不随鼠标移动重布局。
                Chart {
                    ForEach(points) { point in
                        if let balance = point.numericBalance {
                            LineMark(
                                x: .value("时间", point.observedAt),
                                y: .value("Credits", balance)
                            )
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(.tint)
                        }
                    }
                }
                .chartLegend(.hidden)
                .chartYScale(domain: Self.creditsDomain(points.compactMap(\.numericBalance)))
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
                    if ticks.count == 6 {
                        let span = ticks[5].timeIntervalSince(ticks[0])
                        AxisMarks(preset: .aligned, values: Array(ticks[1...4])) { value in
                            AxisGridLine().foregroundStyle(.secondary.opacity(0.14))
                            if let date = value.as(Date.self) {
                                AxisValueLabel { axisLabelText(date, span: span) }
                            }
                        }
                        AxisMarks(values: [ticks[0]]) { value in
                            if let date = value.as(Date.self) {
                                AxisValueLabel(anchor: .topLeading) { axisLabelText(date, span: span) }
                            }
                        }
                        AxisMarks(values: [ticks[5]]) { value in
                            if let date = value.as(Date.self) {
                                AxisValueLabel(anchor: .topTrailing) { axisLabelText(date, span: span) }
                            }
                        }
                    }
                }
                .chartYAxisLabel("Credits", position: .leading, alignment: .center)
                .chartXAxisLabel("时间", position: .bottom, alignment: .center)
                .chartXSelection(value: $selectedCreditsDate)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let point = selected,
                           let balance = point.numericBalance,
                           let plot = proxy.plotFrame.map({ geometry[$0] }),
                           let x = proxy.position(forX: point.observedAt),
                           let y = proxy.position(forY: balance) {
                            Rectangle()
                                .fill(Color.secondary)
                                .frame(width: 1, height: plot.height)
                                .position(x: plot.minX + x, y: plot.midY)
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 9, height: 9)
                                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                .position(x: plot.minX + x, y: plot.minY + y)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .frame(minHeight: 220)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .help("移动指针查看最接近该时刻的 Credits balance")
                // 悬停信息在图表下方：固定高度、彩色数值，与额度窗口趋势一致。
                HStack(spacing: 14) {
                    if let point = selected, let balance = point.numericBalance {
                        Text(Self.timestampFormatter.string(from: point.observedAt))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text("\(QuotaSnapshot.format(percent: balance)) Credits")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(.tint)
                        Spacer(minLength: 0)
                    } else {
                        Text("移动指针查看该时刻 Credits balance；趋势按显示范围抽样，原始记录完整。")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 30)
                .padding(.horizontal, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeaderLine("Credits 状态为服务端原值；差值只表示相邻观测变化，不推断为消费或充值。")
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
                .frame(minHeight: 220)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private var resetContent: some View {
        VStack(spacing: 8) {
            sectionHeaderLine(
                model.historyResetObservations.isEmpty
                    ? ""
                    : "显示 \(filteredResetObservations.count) / \(model.historyResetObservations.count) 个重置事件"
            )
            if model.historyResetObservations.isEmpty {
                ContentUnavailableView(
                    "尚未观察到重置",
                    systemImage: "arrow.counterclockwise.circle",
                    description: Text("只有相邻原始记录出现额度回升，或重置周期发生窗口量级的切换，才会记录事件。滚动的预计重置时间不会被误判。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredResetObservations.isEmpty {
                ContentUnavailableView(
                    "当前筛选下没有重置事件",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("点击上方胶囊选择要显示的额度窗口，至少保留一个。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredResetObservations) { observation in
                            resetCard(observation)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeaderLine("每一行是一次成功刷新中的一个额度窗口；当前显示 \(filteredRawSamples.count) 条。")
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
                .frame(minHeight: 220)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
