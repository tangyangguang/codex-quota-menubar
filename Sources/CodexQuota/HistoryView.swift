import AppKit
import Charts
import SwiftUI

struct HistoryView: View {
    @Bindable var model: AppModel
    @State private var range: HistoryRange = .day
    @State private var visibleStreamIDs: Set<String> = []
    @State private var selectedDate: Date?
    @State private var focusesYAxis = true

    private struct LoadRequest: Hashable {
        let range: String
        let revision: Int
        let accountKey: String?
    }

    private var visiblePoints: [HistoryPoint] {
        model.historyPoints.filter { visibleStreamIDs.contains($0.streamID) }
    }

    private var streamNames: [String: String] {
        Dictionary(uniqueKeysWithValues: model.historyStreams.map { ($0.id, $0.displayName) })
    }

    private var resetDates: [Date] {
        var seconds = Set<Int64>()
        return visiblePoints.compactMap { point in
            guard point.resetObserved else { return nil }
            let value = Int64(point.observedAt.timeIntervalSince1970.rounded())
            return seconds.insert(value).inserted ? point.observedAt : nil
        }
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
        .sorted { (streamNames[$0.streamID] ?? $0.streamID) < (streamNames[$1.streamID] ?? $1.streamID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            Divider()
            if model.currentHistoryAccountKey == nil {
                ContentUnavailableView(
                    "暂无账号数据",
                    systemImage: "person.crop.circle.badge.questionmark",
                    description: Text("成功读取一次 Codex 额度后即可查看历史。")
                )
            } else if model.isLoadingHistory && model.historyPoints.isEmpty {
                ProgressView("正在读取历史…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.historyPoints.isEmpty {
                ContentUnavailableView(
                    "暂无历史记录",
                    systemImage: "chart.xyaxis.line",
                    description: Text("应用会在每次实时刷新成功后自动记录。")
                )
            } else {
                chart
                selectionSummary
            }
            if let error = model.historyErrorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(18)
        .frame(minWidth: 620, minHeight: 380)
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
                Text("剩余额度随时间变化 · 原始记录长期保留")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("时间范围", selection: $range) {
                ForEach(HistoryRange.allCases) { value in
                    Text(value.label).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 300)
            Toggle(isOn: $focusesYAxis) {
                Label("聚焦", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .toggleStyle(.button)
            .help(focusesYAxis ? "当前聚焦数值变化；点击切换到 0–100%" : "当前显示 0–100%；点击聚焦数值变化")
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
            .disabled(model.historyStreams.isEmpty)
        }
    }

    private var chart: some View {
        Chart {
            ForEach(visiblePoints) { point in
                LineMark(
                    x: .value("时间", point.observedAt),
                    y: .value("剩余", point.remainingPercent),
                    series: .value("配额", streamNames[point.streamID] ?? point.streamID)
                )
                .foregroundStyle(by: .value("配额", streamNames[point.streamID] ?? point.streamID))
                .interpolationMethod(.stepEnd)
            }
            ForEach(resetDates, id: \.self) { date in
                RuleMark(x: .value("观察到重置", date))
                    .foregroundStyle(.secondary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let selectedDate {
                RuleMark(x: .value("选择", selectedDate))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, alignment: .leading, spacing: 6) {
                        selectionTooltip
                    }
                ForEach(selectedPoints) { point in
                    PointMark(
                        x: .value("选中时间", point.observedAt),
                        y: .value("选中额度", point.remainingPercent)
                    )
                    .foregroundStyle(by: .value("配额", streamNames[point.streamID] ?? point.streamID))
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
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.14))
                AxisValueLabel(format: range == .day
                    ? .dateTime.hour().minute()
                    : .dateTime.month().day().hour())
            }
        }
        .chartYAxisLabel("剩余百分比", position: .leading, alignment: .center)
        .chartXAxisLabel("时间", position: .bottom, alignment: .center)
        .chartXSelection(value: $selectedDate)
        .frame(minHeight: 280)
        .help("移动指针查看该时刻各额度窗口的数值")
    }

    private var selectionTooltip: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(selectedDate ?? .now, format: .dateTime.month().day().hour().minute().second())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            ForEach(selectedPoints) { point in
                Text("\(streamNames[point.streamID] ?? point.streamID)  \(QuotaSnapshot.format(percent: point.remainingPercent))%")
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
            Text("将指针移到折线上可查看具体时间和额度。虚线表示两次刷新之间观察到重置。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 14) {
                Text(selectedDate ?? .now, format: .dateTime.month().day().hour().minute().second())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                ForEach(selectedPoints) { point in
                    Text("\(streamNames[point.streamID] ?? point.streamID) \(QuotaSnapshot.format(percent: point.remainingPercent))%")
                        .font(.caption.weight(.medium).monospacedDigit())
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        }
    }
}
