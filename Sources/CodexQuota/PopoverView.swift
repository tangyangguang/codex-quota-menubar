import AppKit
import Charts
import SwiftUI

struct PopoverView: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var model: AppModel
    @State private var isShowingSettings = false
    @State private var isConfirmingHistoryClear = false
    @State private var compactSelectedDate: Date?
    @State private var diagnosticMessage: String?
    @State private var isRunningDiagnostic = false
    @State private var isShowingErrorDetails = false
    @State private var isShowingAuthHelp = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 E HH:mm"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let nextRefreshFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// 趋势 X 轴标签：固定紧凑数字格式，不随系统语言变长（避免“8月27日”重叠）。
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

    private func compactAxisLabel(_ date: Date, span: TimeInterval) -> String {
        // 格式按实际数据跨度决定，而不是按所选范围：
        // 数据不足一天（哪怕切到 7D）也用时:分，避免多个刻度落在同一天。
        span >= 36 * 3600
            ? Self.axisDayFormatter.string(from: date)
            : Self.axisHourFormatter.string(from: date)
    }

    /// 5 个等分刻度（含首尾）：最右标签就是最新数据时间，边缘标签用锚点防溢出。
    private func compactTickDates(first: Date?, last: Date?) -> [Date] {
        guard let first, let last, last.timeIntervalSince(first) > 60 else { return [] }
        let span = last.timeIntervalSince(first)
        return (0...4).map { first.addingTimeInterval(span * Double($0) / 4) }
    }

    /// 轴标签文本（9pt 等宽数字，紧凑格式）。
    private func compactAxisLabelText(_ date: Date, span: TimeInterval) -> some View {
        Text(compactAxisLabel(date, span: span))
            .font(.system(size: 9))
            .monospacedDigit()
    }

    /// 浮层趋势图的范围切换：等宽小胶囊，字号与“趋势”标签一致，不抢视觉。
    private var compactRangePicker: some View {
        HStack(spacing: 2) {
            ForEach([(1, "24H"), (7, "7D")], id: \.0) { days, label in
                let selected = model.compactTrendDays == days
                Button {
                    model.setCompactTrendDays(days)
                } label: {
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .frame(width: 34, height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selected ? Color.accentColor.opacity(0.18) : Color.clear)
                        )
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .overlay(
            Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
    }

    var body: some View {
        Group {
            if isShowingSettings {
                settingsView
            } else {
                mainView
            }
        }
        .padding(20)
        .frame(width: 360)
        .onReceive(NotificationCenter.default.publisher(for: .reopenHistoryWindow)) { _ in
            showHistoryWindow()
        }
        .confirmationDialog(
            "清空当前账号的全部额度历史？",
            isPresented: $isConfirmingHistoryClear
        ) {
            Button("清空历史", role: .destructive) {
                Task { await model.clearCurrentAccountHistory() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作不可撤销，不会影响 Codex 登录态或服务端额度。")
        }
        .alert("本地会话诊断", isPresented: Binding(
            get: { diagnosticMessage != nil },
            set: { if !$0 { diagnosticMessage = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(diagnosticMessage ?? "")
        }
    }

    // MARK: - 主页面

    private var mainView: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            identityStatusCard
            if let error = model.errorMessage {
                errorStrip(error)
            }
            metricSelectionSection
            bigQuota
            windowOverviewSection
            trendSection
            Divider()
            footer
        }
    }

    /// 固定单行错误条：点击弹出完整详情（可选择、可复制），绝不多行撑高浮层。
    private func errorStrip(_ error: String) -> some View {
        Button {
            isShowingErrorDetails = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                Text(error)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "doc.on.doc")
                    .font(.caption2)
            }
            .foregroundStyle(.orange)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: 18)
        .help("点击查看并复制完整错误信息")
        .popover(isPresented: $isShowingErrorDetails) {
            VStack(alignment: .leading, spacing: 10) {
                Label("刷新错误详情", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                ScrollView {
                    Text(error)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 130)
                HStack {
                    Text("复制后可直接粘贴反馈或排查")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("关闭") {
                        isShowingErrorDetails = false
                    }
                    Button("复制错误信息") {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(error, forType: .string)
                    }
                }
            }
            .padding(14)
            .frame(width: 330)
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("Codex 额度")
                    .font(.headline)
            }
            Spacer()
            if model.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                model.hideAccountEmail.toggle()
            } label: {
                Image(systemName: model.hideAccountEmail ? "eye.slash" : "eye")
            }
            .buttonStyle(.plain)
            .focusable(false)
            // 掩码只是视图开关，不是警告：任何状态都用次要色，避免抢走视觉焦点。
            .foregroundStyle(.secondary)
            .opacity(model.hideAccountEmail ? 1 : 0.55)
            .help(model.hideAccountEmail ? "账号邮箱已隐藏，点击显示" : "隐藏账号邮箱")
            Button {
                model.settingsDidAppear()
                withAnimation(.easeInOut(duration: 0.15)) {
                    isShowingSettings = true
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(.secondary)
            .help("设置")
        }
    }

    /// 身份 + 状态合并为一张两行紧凑卡片，替代原来的身份卡、额度详情、状态三个重块。
    @ViewBuilder
    private var identityStatusCard: some View {
        if let installation = model.displaySnapshot?.installation {
            VStack(alignment: .leading, spacing: 4) {
                // 第 1 行：套餐 · 登录方式 · 邮箱（眼睛按钮可掩码）
                HStack(spacing: 6) {
                    Circle()
                        .fill(Self.planAccentColor(planType: installation.planType, accountType: installation.accountType))
                        .frame(width: 7, height: 7)
                    Text(Self.identityTitle(for: installation))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if let email = installation.accountEmail, !email.isEmpty {
                        Text(model.hideAccountEmail ? "••••••" : email)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if installation.requiresOpenaiAuth {
                        Button {
                            isShowingAuthHelp = true
                        } label: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("账号需要重新认证，点击查看处理方法")
                        .popover(isPresented: $isShowingAuthHelp) {
                            let isChatGPTApp = model.displaySnapshot?.installation?.path.contains("ChatGPT.app") == true
                            VStack(alignment: .leading, spacing: 10) {
                                Label("账号需要重新认证", systemImage: "exclamationmark.triangle.fill")
                                    .font(.headline)
                                    .foregroundStyle(.orange)
                                Text(isChatGPTApp
                                     ? "Codex 服务返回该账号的登录态已失效，额度可能无法刷新。点击下方按钮打开 ChatGPT 应用完成授权，然后回到这里点“重新刷新”。"
                                     : "Codex 服务返回该账号的登录态已失效，额度可能无法刷新。点击下方按钮会打开终端并自动运行 codex login，按提示在浏览器完成授权，然后回到这里点“重新刷新”。")
                                    .font(.caption)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack {
                                    Button("知道了") {
                                        isShowingAuthHelp = false
                                    }
                                    Spacer()
                                    Button("重新刷新") {
                                        isShowingAuthHelp = false
                                        model.refresh()
                                    }
                                    Button(isChatGPTApp ? "打开 ChatGPT" : "在终端中登录") {
                                        model.startReauthentication()
                                    }
                                }
                            }
                            .padding(14)
                            .frame(width: 340)
                        }
                    }
                }
                // 第 2 行：数据源与刷新状态；失败时可点击重试。
                statusLine
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.05))
            )
        } else {
            // 首次启动还没拿到账号时，状态行单独占位。
            statusLine
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.05))
                )
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if model.errorMessage != nil {
            Button {
                model.refresh()
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                    Text("刷新失败，点击重试")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 0)
                    if let observedAt = model.displaySnapshot?.observedAt {
                        Text("上次 \(Self.timeFormatter.string(from: observedAt))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }
            }
            .buttonStyle(.plain)
        } else if let snapshot = model.displaySnapshot {
            HStack(spacing: 6) {
                Circle()
                    .fill(snapshot.source == .appServer ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                Text(snapshot.source.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("更新 \(Self.timeFormatter.string(from: snapshot.observedAt))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer(minLength: 0)
                if let next = model.nextScheduledRefreshAt {
                    Text("下次 \(Self.nextRefreshFormatter.string(from: next))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
        } else {
            HStack(spacing: 6) {
                Circle().fill(Color.secondary).frame(width: 6, height: 6)
                Text("正在读取额度…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var metricSelectionSection: some View {
        if let snapshot = model.displaySnapshot, !snapshot.windows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("菜单栏显示")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .tracking(0.5)
                HStack(spacing: 6) {
                    ForEach(snapshot.displayOrderedWindows, id: \.streamID) { window in
                        metricButton(
                            id: window.streamID,
                            title: Self.metricSelectionTitle(window, among: snapshot.displayOrderedWindows),
                            value: "\(QuotaSnapshot.format(percent: window.remainingPercent))%",
                            help: window.displayName
                        )
                    }
                    if model.creditsShouldOfferQuickSelection {
                        metricButton(
                            id: AppModel.creditsMetricID,
                            title: "Credits",
                            value: model.displaySnapshot?.credits?.compactValueText ?? "--",
                            help: "Credits"
                        )
                    }
                }
            }
        }
    }

    private func metricButton(id: String, title: String, value: String, help: String) -> some View {
        let isSelected = model.selectedMetricID == id
            || (model.selectedMetricID == nil && id == model.displayWindow?.streamID)
        return Button {
            model.selectMetric(id: id)
        } label: {
            VStack(spacing: 1) {
                Text(title).lineLimit(1)
                Text(value).fontWeight(.semibold).monospacedDigit().lineLimit(1)
            }
            .font(.caption)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("菜单栏显示：\(help)")
    }

    @ViewBuilder
    private var bigQuota: some View {
        if model.isDisplayingCredits {
            VStack(alignment: .leading, spacing: 2) {
                if let credits = model.displaySnapshot?.credits {
                    if let balance = credits.numericBalance {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(QuotaSnapshot.format(percent: balance))
                                .font(.system(size: 56, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("Credits")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(credits.compactValueText)
                            .font(.system(size: 36, weight: .semibold, design: .rounded))
                    }
                } else {
                    Text("--")
                        .font(.system(size: 56, weight: .semibold, design: .rounded))
                }
                if let window = model.displayWindow {
                    Text("\(window.displayName)剩余 \(QuotaSnapshot.format(percent: window.remainingPercent))%")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(height: 88, alignment: .topLeading)
        } else if let window = model.displayWindow {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(QuotaSnapshot.format(percent: window.remainingPercent))
                        .font(.system(size: 56, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("%")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                Text("\(WindowKindDisplay.subtitle(for: window)) · \(Self.timeRemaining(until: window.resetsAt))后重置")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(height: 88, alignment: .topLeading)
            if model.windowPreferenceIsFallback && !model.isDisplayingCredits {
                Label("当前账号未返回 \(model.windowPreference.label)，已自动回退", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        } else if model.isRefreshing {
            Text("正在读取额度…")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(height: 88, alignment: .leading)
        } else {
            Text("暂无额度数据")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(height: 88, alignment: .leading)
        }
    }

    // MARK: - 窗口与重置券

    /// 全部额度窗口一览：无标题、行距收紧；重置券压缩为最后一行。
    @ViewBuilder
    private var windowOverviewSection: some View {
        if let snapshot = model.displaySnapshot, !snapshot.windows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(snapshot.displayOrderedWindows, id: \.streamID) { window in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(Self.windowDisplayName(window))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text("\(QuotaSnapshot.format(percent: window.remainingPercent))%")
                            .fontWeight(window.streamID == model.displayWindow?.streamID ? .semibold : .regular)
                            .monospacedDigit()
                        Text(Self.timeRemaining(until: window.resetsAt))
                            .foregroundStyle(.tertiary)
                            .frame(width: 88, alignment: .trailing)
                            .lineLimit(1)
                    }
                    .font(.system(size: 12))
                    .help("\(Self.dateFormatter.string(from: window.resetsAt)) 重置 · \(Self.windowLengthText(minutes: window.windowMinutes))")
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Credits")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(snapshot.credits?.displayText ?? "—")
                        .fontWeight(model.isDisplayingCredits ? .semibold : .regular)
                        .monospacedDigit()
                }
                .font(.system(size: 12))
                .help("Codex 服务返回的 Credits.balance；没有币种信息，不代表特定货币")
                if let credits = snapshot.resetCredits, credits.availableCount > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("额度重置券")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(resetCreditsText(credits))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .help(credits.credits.count < credits.availableCount
                          ? "服务仅返回了部分详情，可用总数以服务端计数为准"
                          : "可用额度重置券，应用只读展示，不会代为使用")
                }
            }
        }
    }

    private func resetCreditsText(_ credits: ResetCreditInfo) -> String {
        if let expiry = credits.credits.compactMap(\.expiresAt).min() {
            return "\(credits.availableCount) 张 · \(Self.dateFormatter.string(from: expiry))到期"
        }
        return "\(credits.availableCount) 张"
    }

    private var compactSelectedPoint: HistoryPoint? {
        guard !model.recentHistoryPoints.isEmpty else { return nil }
        guard let compactSelectedDate else { return model.recentHistoryPoints.last }
        return model.recentHistoryPoints.min {
            abs($0.observedAt.timeIntervalSince(compactSelectedDate))
                < abs($1.observedAt.timeIntervalSince(compactSelectedDate))
        }
    }

    private var compactSelectedCreditPoint: CreditsHistoryPoint? {
        let values = model.recentCreditsPoints.filter { $0.numericBalance != nil }
        guard !values.isEmpty else { return nil }
        guard let compactSelectedDate else { return values.last }
        return values.min {
            abs($0.observedAt.timeIntervalSince(compactSelectedDate))
                < abs($1.observedAt.timeIntervalSince(compactSelectedDate))
        }
    }

    private var compactYDomain: ClosedRange<Double> {
        HistoryChartScale.domain(
            values: model.recentHistoryPoints.map(\.remainingPercent),
            focused: true
        )
    }

    @ViewBuilder
    private var trendSection: some View {
        if model.isDisplayingCredits {
            creditsTrendSection
        } else {
            quotaTrendSection
        }
    }

    @ViewBuilder
    private var quotaTrendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("趋势")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .tracking(0.5)
                compactRangePicker
                if let point = compactSelectedPoint {
                    Text("\(Self.timeFormatter.string(from: point.observedAt)) · \(QuotaSnapshot.format(percent: point.remainingPercent))%")
                        .font(.caption.monospacedDigit().weight(.medium))
                }
                Spacer()
                Button { showHistoryWindow() } label: {
                    Label("打开历史", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if model.recentHistoryPoints.count >= 2 {
                let ticks = compactTickDates(
                    first: model.recentHistoryPoints.first?.observedAt,
                    last: model.recentHistoryPoints.last?.observedAt
                )
                Chart {
                    ForEach(model.recentHistoryPoints) { point in
                        LineMark(
                            x: .value("时间", point.observedAt),
                            y: .value("剩余", point.remainingPercent)
                        )
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(.tint)
                    }
                    if let point = compactSelectedPoint, compactSelectedDate != nil {
                        RuleMark(x: .value("选择时间", point.observedAt))
                            .foregroundStyle(.secondary)
                        PointMark(
                            x: .value("时间", point.observedAt),
                            y: .value("剩余", point.remainingPercent)
                        )
                        .symbolSize(35)
                        .foregroundStyle(.tint)
                    }
                }
                .chartYScale(domain: compactYDomain)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.18))
                        AxisValueLabel {
                            if let number = value.as(Double.self) {
                                Text("\(Int(number.rounded()))%")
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
                                AxisValueLabel { compactAxisLabelText(date, span: span) }
                            }
                        }
                        AxisMarks(values: [ticks[0]]) { value in
                            if let date = value.as(Date.self) {
                                AxisValueLabel(anchor: .topLeading) { compactAxisLabelText(date, span: span) }
                            }
                        }
                        AxisMarks(values: [ticks[4]]) { value in
                            if let date = value.as(Date.self) {
                                AxisValueLabel(anchor: .topTrailing) { compactAxisLabelText(date, span: span) }
                            }
                        }
                    }
                }
                .chartXSelection(value: $compactSelectedDate)
                .frame(height: 112)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                .help("移动指针查看该时刻的剩余额度")
            } else {
                Text("历史正在累积，成功刷新两次后显示趋势。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .padding(.horizontal, 10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    @ViewBuilder
    private var creditsTrendSection: some View {
        let numericPoints = model.recentCreditsPoints.filter { $0.numericBalance != nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Credits 趋势")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .tracking(0.5)
                compactRangePicker
                if let point = compactSelectedCreditPoint, let balance = point.numericBalance {
                    Text("\(Self.timeFormatter.string(from: point.observedAt)) · \(QuotaSnapshot.format(percent: balance))")
                        .font(.caption.monospacedDigit().weight(.medium))
                }
                Spacer()
                Button { showHistoryWindow() } label: {
                    Label("打开历史", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if numericPoints.count >= 2 {
                let ticks = compactTickDates(
                    first: numericPoints.first?.observedAt,
                    last: numericPoints.last?.observedAt
                )
                Chart {
                    ForEach(numericPoints) { point in
                        if let balance = point.numericBalance {
                            LineMark(
                                x: .value("时间", point.observedAt),
                                y: .value("Credits", balance)
                            )
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(.tint)
                        }
                    }
                    if let point = compactSelectedCreditPoint,
                       let balance = point.numericBalance,
                       compactSelectedDate != nil {
                        RuleMark(x: .value("选择时间", point.observedAt))
                            .foregroundStyle(.secondary)
                        PointMark(
                            x: .value("时间", point.observedAt),
                            y: .value("Credits", balance)
                        )
                        .symbolSize(35)
                        .foregroundStyle(.tint)
                    }
                }
                .chartYScale(domain: Self.creditsDomain(numericPoints.compactMap(\.numericBalance)))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.18))
                        AxisValueLabel {
                            if let number = value.as(Double.self) {
                                Text(QuotaSnapshot.format(percent: number))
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
                                AxisValueLabel { compactAxisLabelText(date, span: span) }
                            }
                        }
                        AxisMarks(values: [ticks[0]]) { value in
                            if let date = value.as(Date.self) {
                                AxisValueLabel(anchor: .topLeading) { compactAxisLabelText(date, span: span) }
                            }
                        }
                        AxisMarks(values: [ticks[4]]) { value in
                            if let date = value.as(Date.self) {
                                AxisValueLabel(anchor: .topTrailing) { compactAxisLabelText(date, span: span) }
                            }
                        }
                    }
                }
                .chartXSelection(value: $compactSelectedDate)
                .frame(height: 112)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            } else {
                Text("Credits 历史正在累积，成功刷新两次后显示趋势。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .padding(.horizontal, 10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    private var footer: some View {
        HStack {
            Button { showHistoryWindow() } label: {
                Label("历史", systemImage: "chart.xyaxis.line")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .focusable(false)
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - 设置页面

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isShowingSettings = false
                    }
                } label: {
                    Image(systemName: "chevron.left")
                    Text("返回")
                }
                .buttonStyle(.plain)
                .focusable(false)
                .font(.callout)
                .foregroundStyle(.secondary)

                Spacer()

                Text("设置")
                    .font(.headline)
            }

            Divider()

            // 显示窗口
            VStack(alignment: .leading, spacing: 4) {
                Text("显示窗口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(WindowPreference.allCases) { pref in
                    preferenceRow(pref: pref)
                }
                Text("菜单栏和面板会显示所选窗口的剩余百分比；主页面可随时选择具体窗口或 Credits。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                Toggle("窗口为 0% 且 Credits 可用时自动切换", isOn: $model.autoSwitchToCreditsWhenWindowEmpty)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .padding(.top, 4)
            }

            Divider()

            // 账号选择
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("显示哪个 Codex 账号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.isInspectingInstallations {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                Picker("", selection: $model.selectedInstallationID) {
                    Text("自动选择（优先 ChatGPT）")
                        .tag("")
                    ForEach(model.installations) { installation in
                        Text("\(installation.displayName) · \(installation.accountLabel(maskingEmail: model.hideAccountEmail))")
                            .tag(installation.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("选定后只读取该安装，不会静默切换到其他账号。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Divider()

            // 历史存储
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("额度历史")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.historyDatabaseSizeText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("每次实时刷新成功后记录；原始数据不自动删除。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                HStack {
                    Button { showHistoryWindow() } label: {
                        Label("查看历史", systemImage: "chart.xyaxis.line")
                    }
                    Spacer()
                    Button("清空当前账号历史", role: .destructive) {
                        isConfirmingHistoryClear = true
                    }
                    .disabled(model.currentHistoryAccountKey == nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
            }

            Divider()

            // 诊断
            VStack(alignment: .leading, spacing: 5) {
                Text("诊断")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button {
                        isRunningDiagnostic = true
                        Task {
                            diagnosticMessage = await model.loadLocalSessionDiagnostic()
                            isRunningDiagnostic = false
                        }
                    } label: {
                        if isRunningDiagnostic {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("读取本地会话快照", systemImage: "stethoscope")
                        }
                    }
                    .disabled(isRunningDiagnostic)
                    Spacer()
                }
                Text("app-server 不可用时的只读诊断：读取 ~/.codex/sessions 中最近的额度快照，不写入历史。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Divider()

            // 刷新间隔
            VStack(alignment: .leading, spacing: 4) {
                Text("自动刷新间隔")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(RefreshInterval.allCases) { interval in
                    Button {
                        model.refreshInterval = interval
                    } label: {
                        HStack {
                            Text(interval.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if model.refreshInterval == interval {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 5)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(model.refreshInterval == interval
                                      ? Color.primary.opacity(0.06)
                                      : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .font(.callout)
                }
            }
        }
    }

    // MARK: - 辅助

    private func showHistoryWindow() {
        // 历史窗口打开期间让应用出现在 Dock：被其他窗口覆盖时可从 Dock 切回；
        // 窗口关闭后由 AppDelegate 切回 accessory，菜单栏项目始终保留。
        NSApplication.shared.setActivationPolicy(.regular)
        model.requestHistory(model.isDisplayingCredits ? .credits : .windows)
        openWindow(id: "history")
        // LSUIElement 菜单栏应用不会自动激活新窗口。等 SwiftUI 建窗后主动前置，并收起菜单浮层。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            let application = NSApplication.shared
            guard let historyWindow = application.windows.first(where: { $0.title == "额度历史" }) else {
                return
            }
            for window in application.windows where window !== historyWindow && window.title.isEmpty {
                window.orderOut(nil)
            }
            application.activate(ignoringOtherApps: true)
            historyWindow.makeKeyAndOrderFront(nil)
        }
    }

    private func preferenceRow(pref: WindowPreference) -> some View {
        Button {
            model.windowPreference = pref
        } label: {
            HStack {
                Text(pref.label)
                    .foregroundStyle(.primary)
                Spacer()
                if model.windowPreference == pref {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(model.windowPreference == pref
                          ? Color.primary.opacity(0.06)
                          : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .focusable(false)
        .font(.callout)
    }

    private static func planDisplayName(planType: String?) -> String {
        switch planType {
        case "free": return "Free"
        case "go": return "Go"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business", "self_serve_business_usage_based": return "Business"
        case "enterprise", "enterprise_cbp_usage_based": return "Enterprise"
        case "edu": return "Edu"
        case nil, "": return "未识别"
        default: return planType!
        }
    }

    /// 身份卡上的标题：`套餐 · 登录方式`。
    private static func identityTitle(for installation: CodexInstallation) -> String {
        let plan = planDisplayName(planType: installation.planType)
        let provider = AccountProvider(raw: installation.accountType).displayName
        if plan == "未识别" {
            return provider
        }
        return "\(plan) · \(provider)"
    }

    /// plan 颜色映射。用于身份卡圆点。
    static func planAccentColor(planType: String?, accountType: String?) -> Color {
        if accountType == "amazonBedrock" { return .orange }
        switch planType {
        case "free": return .gray
        case "go": return .teal
        case "plus": return .blue
        case "pro": return .purple
        case "prolite": return .indigo
        case "team": return .orange
        case "business", "self_serve_business_usage_based": return .orange
        case "enterprise", "enterprise_cbp_usage_based": return .red
        case "edu": return .green
        default: return .gray
        }
    }

    private static func windowDisplayName(_ window: RateWindow) -> String {
        window.displayName
    }

    private static func shortMetricName(_ window: RateWindow) -> String {
        AppModel.shortMetricName(for: window)
    }

    private static func metricSelectionTitle(_ window: RateWindow, among windows: [RateWindow]) -> String {
        let short = shortMetricName(window)
        let hasDuplicate = windows.filter { shortMetricName($0) == short }.count > 1
        guard hasDuplicate else { return short }
        if let label = window.label, !label.isEmpty { return label }
        return window.kind.displayName(windowMinutes: window.windowMinutes)
    }

    private static func creditsDomain(_ values: [Double]) -> ClosedRange<Double> {
        guard let minimum = values.min(), let maximum = values.max() else { return 0...1 }
        let span = max(1, maximum - minimum)
        let lower = max(0, floor(minimum - span * 0.12))
        let upper = max(lower + 1, ceil(maximum + span * 0.08))
        return lower...upper
    }

    private static func timeRemaining(until date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天" }
        if hours > 0 { return minutes > 0 ? "\(hours) 小时 \(minutes) 分" : "\(hours) 小时" }
        if minutes > 0 { return "\(minutes) 分钟" }
        return "不到 1 分钟"
    }

    private static func windowLengthText(minutes: Double) -> String {
        if minutes <= 0 { return "未知" }
        let days = minutes / (24 * 60)
        if abs(days - days.rounded()) < 0.05 {
            return "\(Int(days.rounded())) 天"
        }
        let hours = minutes / 60
        if abs(hours - hours.rounded()) < 0.05 {
            return "\(Int(hours.rounded())) 小时"
        }
        return String(format: "%.0f 分钟", minutes)
    }
}

enum WindowKindDisplay {
    /// 大数字下方同时显示服务端名称和实际周期，不暴露 primary / secondary 协议槽位。
    static func subtitle(for window: RateWindow) -> String {
        "\(window.displayName)剩余"
    }
}
