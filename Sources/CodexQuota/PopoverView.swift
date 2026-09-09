import AppKit
import Charts
import SwiftUI

struct PopoverView: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var model: AppModel
    @State private var isShowingSettings = false
    @State private var isShowingNetwork = false
    @State private var isConfirmingHistoryClear = false
    @State private var isShowingErrorDetails = false
    @State private var isShowingResetCredits = false
    @State private var contentHeight: CGFloat = 600
    @State private var settingsContentHeight: CGFloat = 360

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
                .focusable(false)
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
        .padding(16)
        .frame(width: 390)
        // 稳定阅读底色，避免背后的网页或窗口颜色透过面板干扰数字和图表。
        .background(Color(nsColor: .windowBackgroundColor))
        // 浮层每次打开都会触发 onAppear（面板关闭后内容视图保活、不重建），
        // 在此复位：下次打开回到默认额度面板，而不是停在设置页。
        .onAppear {
            isShowingSettings = false
            isShowingErrorDetails = false
            isShowingResetCredits = false
            isShowingNetwork = false
        }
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
    }

    // MARK: - 主页面

    private var mainView: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            identityStatusCard
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    windowOverviewSection
                    panelCard {
                        trendSection
                    }
                    creditsSection
                    resetCreditsSection
                }
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: QuotaPanelHeightKey.self, value: geometry.size.height)
                    }
                }
            }
            .frame(height: min(contentHeight, maximumContentHeight))
            .onPreferenceChange(QuotaPanelHeightKey.self) { contentHeight = $0 }
            Divider()
            footer
        }
    }

    private var maximumContentHeight: CGFloat {
        // 预留菜单栏、面板头尾与屏幕边距；内容少时按自然高度展示。
        max(240, min(720, (NSScreen.main?.visibleFrame.height ?? 850) - 170))
    }

    private func panelCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.045), lineWidth: 0.5))
    }

    /// 错误详情弹窗：建议说明 + 原始错误；网络诊断请用底部工具栏的网络按钮。
    /// 按钮按甄别后的错误类型给（网络问题不诱导登录）。
    @ViewBuilder
    private func errorDetailsContent(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("刷新错误详情", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Spacer()
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(error, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(.secondary)
                .help("复制错误信息")
            }

            Text(guidanceText())
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if case .running = model.reauthStatus {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("浏览器已打开，请在浏览器中完成授权，成功后会自动刷新。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if case .failed(let message) = model.reauthStatus {
                Text("登录未能启动：\(message)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("原始错误")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                ScrollView {
                    Text(error)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 64)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            }

            HStack {
                Spacer()
                Button("关闭") {
                    isShowingErrorDetails = false
                }
                Button("重试") {
                    isShowingErrorDetails = false
                    model.refresh()
                }
                if model.errorKind == .auth {
                    Button("重新登录") {
                        isShowingErrorDetails = false
                        model.startReauthentication()
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    /// 相对时间：刚刚 / N 分钟前 / N 小时前 / N 天前。
    static func timeAgo(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        return "\(hours / 24) 天前"
    }

    /// 状态行上的简洁错误原因：认证错误探测中显中性提示，定值后按类型给短语。
    private func statusErrorText(_ message: String) -> String {
        if model.authCheckInProgress { return "读取失败，正在检测网络…" }
        switch model.errorKind ?? QuotaError.classify(message: message) {
        case .auth: return "登录态失效"
        case .network: return "网络连接失败"
        case .other: return message.replacingOccurrences(of: "读取额度失败：", with: "")
        }
    }

    /// 详情弹窗里的建议说明。
    private func guidanceText() -> String {
        if model.authCheckInProgress { return "正在检测网络与登录状态，请稍候…" }
        switch model.errorKind {
        case .network:
            return "暂时连不上 OpenAI，通常是网络或代理（VPN）不稳定。可点底部工具栏的网络按钮诊断，或检查代理后重试，不需要重新登录。"
        case .auth:
            return "Codex 登录态需要刷新，且已确认 OpenAI 认证服务可达。点“重新登录”会在后台启动 codex login，并打开浏览器完成授权。"
        case .other, nil:
            return "读取额度失败。可先重试；若反复出现，点底部工具栏的网络按钮诊断，或复制原始错误信息排查。"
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
            Button {
                model.refresh()
            } label: {
                ZStack {
                    Image(systemName: "arrow.clockwise")
                        .opacity(model.isRefreshing ? 0 : 1)
                    if model.isRefreshing {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isRefreshing)
            .foregroundStyle(.secondary)
            .help("刷新额度")
            .accessibilityLabel("刷新额度")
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
        if let error = model.errorMessage {
            // 失败态与成功态同为固定单行：三角+原因整块点击弹详情；
            // 右侧只放最常用动作（认证类给“重新登录”，都给重试），不换行不撑高。
            HStack(spacing: 6) {
                Button {
                    isShowingErrorDetails = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                        Text(statusErrorText(error))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("点击查看详情与网络诊断")
                .popover(isPresented: $isShowingErrorDetails) {
                    errorDetailsContent(error)
                }
                Spacer(minLength: 0)
                // 展示的是缓存/还原数据时，标注数据新鲜度。
                if let age = model.displaySnapshot.map({ Self.timeAgo($0.observedAt) }) {
                    Text("数据 \(age)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                if model.errorKind == .auth {
                    Button {
                        model.startReauthentication()
                    } label: {
                        Text("重新登录")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .foregroundStyle(.tint)
                    .help("启动 codex login 并打开浏览器授权")
                }
                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(.tint)
                .help("重新刷新")
            }
        } else if let snapshot = model.displaySnapshot {
            HStack(spacing: 6) {
                Circle()
                    .fill(snapshot.source == .appServer ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                Text(snapshot.source.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("· \(Self.timeAgo(snapshot.observedAt))更新")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("数据时间：\(snapshot.observedAt.formatted(date: .numeric, time: .standard))")
                Spacer(minLength: 0)
                if let next = model.nextScheduledRefreshAt {
                    Text("自动刷新")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("更新于 \(Self.timeFormatter.string(from: snapshot.observedAt)) · 下次 \(Self.nextRefreshFormatter.string(from: next))")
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

    // MARK: - 额度窗口、Credits 与重置券

    private var windowOverviewSection: some View {
        panelCard {
            HStack {
                Text("额度窗口").font(.subheadline.weight(.semibold))
                Spacer()
                Text("剩余额度").font(.caption).foregroundStyle(.secondary)
            }
            if let snapshot = model.displaySnapshot, !snapshot.windows.isEmpty {
                VStack(spacing: 4) {
                    ForEach(snapshot.displayOrderedWindows, id: \.streamID) { window in
                        quotaRow(window)
                    }
                }
            } else {
                Text(model.isRefreshing ? "正在读取额度…" : "暂无额度数据")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 18)
            }
        }
    }

    private func quotaRow(_ window: RateWindow) -> some View {
        let selected = !model.isDisplayingCredits && window.streamID == model.displayWindow?.streamID
        return Button {
            model.selectMetric(id: window.streamID)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let label = window.label, !label.isEmpty {
                            Text(label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(window.kind.displayName(windowMinutes: window.windowMinutes))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text("\(QuotaSnapshot.format(percent: window.remainingPercent))%")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .fixedSize()
                }
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.accentColor.opacity(0.10))
                        Capsule().fill(Color.accentColor.opacity(selected ? 0.9 : 0.55))
                            .frame(width: geometry.size.width * window.remainingPercent / 100)
                    }
                }
                .frame(height: 5)
                HStack(spacing: 6) {
                    Text(QuotaPanelPresentation.resetText(until: window.resetsAt))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "pin.fill")
                        .foregroundStyle(Color.accentColor)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(QuotaMetricButtonStyle(selected: selected))
        .help("\(Self.dateFormatter.string(from: window.resetsAt)) 重置 · 点击同步切换菜单栏和趋势")
        .accessibilityValue(selected ? "菜单栏和趋势当前显示此窗口" : "")
    }

    private var creditsSection: some View {
        panelCard {
            Button {
                model.selectMetric(id: AppModel.creditsMetricID)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Credits").font(.subheadline.weight(.semibold))
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .opacity(model.isDisplayingCredits ? 1 : 0)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Text(QuotaPanelPresentation.creditsText(model.displaySnapshot?.credits))
                        .font(.system(
                            size: model.displaySnapshot?.credits?.numericBalance != nil ? 22 : 14,
                            weight: .semibold, design: .rounded
                        ))
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(QuotaMetricButtonStyle(selected: model.isDisplayingCredits))
            .disabled(model.displaySnapshot?.credits == nil)
            .help("Credits 不代表特定货币；点击同步切换菜单栏和趋势")
            .accessibilityValue(model.isDisplayingCredits ? "菜单栏和趋势当前显示 Credits" : "")
        }
    }

    private var resetCreditsSection: some View {
        panelCard {
            HStack(alignment: .firstTextBaseline) {
                Text("额度重置券").font(.subheadline.weight(.semibold))
                Spacer()
                if let credits = model.displaySnapshot?.resetCredits {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(credits.availableCount)")
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("张可用").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if let credits = model.displaySnapshot?.resetCredits {
                if credits.availableCount > 0 || !credits.credits.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(QuotaPanelPresentation.resetCreditExpiryText(credits))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if !credits.credits.isEmpty {
                            Button("详情", systemImage: "chevron.right") {
                                isShowingResetCredits = true
                            }
                            .font(.caption)
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()
                            .popover(isPresented: $isShowingResetCredits) {
                                resetCreditsDetails(credits)
                            }
                        }
                    }
                }
            } else {
                Text("未返回重置券信息")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func resetCreditsDetails(_ credits: ResetCreditInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("额度重置券").font(.headline)
                Spacer()
                Button("关闭") { isShowingResetCredits = false }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Text("可用 \(credits.availableCount) 张 · 仅展示，不会代为使用")
                .font(.caption).foregroundStyle(.secondary)
            if credits.credits.count < credits.availableCount {
                Text("服务仅返回部分详情，可用总数以服务端计数为准。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(credits.credits.enumerated()), id: \.offset) { _, credit in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(credit.title ?? "额度重置券").font(.subheadline.weight(.medium))
                            if let description = credit.description, !description.isEmpty {
                                Text(description).font(.caption).foregroundStyle(.secondary)
                            }
                            Text("发放：\(Self.dateFormatter.string(from: credit.grantedAt))")
                            Text(credit.expiresAt.map { "到期：\(Self.dateFormatter.string(from: $0))" } ?? "未返回到期时间")
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        Divider()
                    }
                }
            }
            .frame(height: min(320, CGFloat(credits.credits.count) * 120))
        }
        .padding(16)
        .frame(width: 350)
    }

    @ViewBuilder
    private var trendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("历史趋势")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                compactRangePicker
            }
            HStack(alignment: .firstTextBaseline) {
                Text(model.isDisplayingCredits ? "Credits" : (model.displayWindow?.displayName ?? "额度窗口"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("完整历史", systemImage: "arrow.up.right") { showHistoryWindow() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
            }
            // 独立 Equatable 子视图：错误弹窗开合等父视图状态变化不会重建图表。
            CompactTrendChart(points: compactTrendPoints, kind: model.isDisplayingCredits ? .credits : .percent)
                .equatable()
        }
    }

    private var compactTrendPoints: [CompactTrendChart.Point] {
        if model.isDisplayingCredits {
            return model.recentCreditsPoints.compactMap { point in
                point.numericBalance.map { CompactTrendChart.Point(date: point.observedAt, value: $0) }
            }
        }
        return model.recentHistoryPoints.map {
            CompactTrendChart.Point(date: $0.observedAt, value: $0.remainingPercent)
        }
    }


    private var footer: some View {
        HStack(spacing: 8) {
            Button { showHistoryWindow() } label: {
                Label("历史", systemImage: "chart.xyaxis.line")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .focusable(false)

            // 网络诊断工具：带健康小圆点，绿=OpenAI 可达、橙=代理不通、灰=未检测。
            Button { isShowingNetwork = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "network")
                    Text("网络")
                    Circle()
                        .fill(networkDotColor)
                        .frame(width: 7, height: 7)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .focusable(false)
            .help("网络诊断：检测代理与 OpenAI 连通性")
            .popover(isPresented: $isShowingNetwork) {
                NetworkPanel(
                    model: model,
                    onRelogin: {
                        isShowingNetwork = false
                        model.startReauthentication()
                    }
                )
            }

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

    /// 底部网络按钮的健康圆点：由每次刷新结果与诊断结论驱动。
    /// 绿=可达 OpenAI，橙=网络/代理不通，灰=启动首轮刷新前未知。
    private var networkDotColor: Color {
        switch model.networkReachable {
        case .some(true): return .green
        case .some(false): return .orange
        case nil: return Color.secondary.opacity(0.4)
        }
    }

    // MARK: - 设置页面

    private var settingsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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

                    let version = AppVersionInfo.current
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("设置")
                            .font(.headline)
                        HStack(spacing: 4) {
                            Text("v\(version.version) (\(version.build))")
                                .monospacedDigit()
                            Text("·")
                            Text(version.revisionText)
                                .font(.system(.caption2, design: .monospaced))
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                        .help(version.buildDate.map { "构建时间 \($0)" } ?? "未写入构建时间")
                    }
                }

                // 账号
                settingsSection(title: "Codex 账号") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            if model.isInspectingInstallations {
                                ProgressView().controlSize(.mini)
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
                        }
                        Text("选定后只读取该安装，不会静默切换到其他账号。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Toggle("隐藏账号邮箱", isOn: $model.hideAccountEmail)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }
                }

                // 刷新与启动
                settingsSection(title: "刷新与启动") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("自动刷新间隔")
                                .font(.caption)
                            Spacer()
                            Picker("", selection: $model.refreshInterval) {
                                ForEach(RefreshInterval.allCases) { interval in
                                    Text(interval.label).tag(interval)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                        Toggle("登录系统后自动启动", isOn: Binding(
                            get: { model.launchAtLoginEnabled },
                            set: { model.setLaunchAtLogin($0) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        if let error = model.launchAtLoginError {
                            Text("设置开机启动失败：\(error)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                    }
                }

                // 历史存储
                settingsSection(title: "额度历史") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("历史数据")
                                .font(.caption)
                            Spacer()
                            Text(model.historyDatabaseSizeText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text("每次实时刷新成功后记录，不自动删除。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Button(role: .destructive) {
                            isConfirmingHistoryClear = true
                        } label: {
                            Text("清空当前账号历史")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .disabled(model.currentHistoryAccountKey == nil)
                    }
                }

            }
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: QuotaPanelHeightKey.self, value: geometry.size.height)
                }
            }
        }
        .frame(height: min(settingsContentHeight, min(520, maximumContentHeight)))
        .onPreferenceChange(QuotaPanelHeightKey.self) { settingsContentHeight = $0 }
    }

    /// 设置页统一的分节容器：小标题 + 卡片式内容。
    private func settingsSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                content()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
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
            // 不把控件设为默认第一响应者，避免历史窗口出现粗焦点框。
            historyWindow.makeFirstResponder(nil)
        }
    }

    private static func planDisplayName(planType: String?) -> String {
        guard let planType, !planType.isEmpty else { return "未识别" }
        return CodexInstallation.displayName(forPlan: planType)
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
        case "business", "self_serve_business_usage_based", "self_serve_business_prolite":
            return .orange
        case "enterprise", "enterprise_cbp_usage_based", "enterprise_cbp_automation", "ent26":
            return .red
        case "edu", "edu_plus", "edu_pro": return .green
        default: return .gray
        }
    }

}

private struct QuotaPanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 选中、悬停和按下各有轻量反馈；原生 Button 保留键盘与辅助功能语义。
private struct QuotaMetricButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        MetricButtonBody(configuration: configuration, selected: selected)
    }

    private struct MetricButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(
                            !isEnabled ? 0 : configuration.isPressed ? 0.16 : selected ? 0.09 : hovered ? 0.04 : 0
                        ))
                }
                .onHover { hovered = $0 }
        }
    }
}
