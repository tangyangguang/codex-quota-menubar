import AppKit
import Charts
import SwiftUI

struct PopoverView: View {
    @Bindable var model: AppModel
    var panelHeight: CGFloat = 620
    var openHistory: () -> Void = {}
    @State private var isShowingSettings = false
    @State private var isShowingNetwork = false
    @State private var isConfirmingHistoryClear = false
    @State private var isShowingErrorDetails = false
    @State private var isShowingResetCredits = false
    @State private var isShowingAllFeedEvents = false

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

    var body: some View {
        Group {
            if isShowingSettings {
                settingsView
            } else {
                mainView
            }
        }
        .padding(12)
        .frame(width: 360, height: panelHeight, alignment: .top)
        // 稳定阅读底色，避免背后的网页或窗口颜色透过面板干扰数字和图表。
        .background(Color(nsColor: .windowBackgroundColor))
        // 保留键盘焦点与激活，只隐藏系统默认的粗焦点框（包含设置及子控件）。
        .focusEffectDisabled()
        // 每次打开新建展示视图；设置和子弹窗不会影响下一次打开。
        .onAppear {
            isShowingSettings = false
            isShowingErrorDetails = false
            isShowingResetCredits = false
            isShowingNetwork = false
            isShowingAllFeedEvents = false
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
        VStack(alignment: .leading, spacing: 8) {
            headerBar
            identityStatusCard
            planSubscriptionCard
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        windowOverviewSection
                        creditsSection
                        panelCard {
                            trendSection
                        }
                        resetCreditsSection.id("resetCredits")
                        if model.showTiboResetFeed {
                            tiboResetFeedSection
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .scrollIndicators(.hidden)
                .onChange(of: isShowingResetCredits) { _, expanded in
                    if expanded {
                        // Reveal the inline details without moving or resizing the popover itself.
                        withAnimation(.easeInOut(duration: 0.15)) {
                            reader.scrollTo("resetCredits", anchor: .bottom)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
        }
    }

    private func panelCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6, content: content)
            .padding(6)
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
                    model.refresh(forcePlanSubscription: true)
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
                // 手动刷新强制同步套餐有效期（跳过 1 小时节流），保证换套餐/续费后立即拿到最新状态。
                model.refresh(forcePlanSubscription: true)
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
            .help("刷新额度（含套餐有效期）")
            .accessibilityLabel("刷新额度（含套餐有效期）")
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
    private var planSubscriptionCard: some View {
        if model.displaySnapshot?.installation?.accountType == "chatgpt" {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("套餐有效期")
                        .font(.caption.weight(.medium))
                    Spacer(minLength: 0)
                    if model.isLoadingPlanSubscription {
                        ProgressView().controlSize(.mini)
                    }
                    if model.planSubscriptionErrorMessage != nil {
                        Button {
                            model.retryPlanSubscription()
                        } label: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("\(model.planSubscriptionErrorMessage ?? "套餐有效期更新失败")；点击重试")
                    }
                }
                if let subscription = model.planSubscription {
                    Text("本期有效至  \(QuotaPanelPresentation.planActiveUntilText(subscription))")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .textSelection(.enabled)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(QuotaPanelPresentation.planCountdownText(
                            until: subscription.activeUntil,
                            now: context.date
                        ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(subscription.activeUntil > context.date ? Color.secondary : Color.orange)
                    }
                } else {
                    Text(model.isLoadingPlanSubscription ? "正在读取套餐有效期…" : "未返回套餐有效期")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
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
                    model.refresh(forcePlanSubscription: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(.tint)
                .help("重新刷新（含套餐有效期）")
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("额度窗口").font(.subheadline.weight(.semibold))
                Spacer()
                Text("剩余额度").font(.caption).foregroundStyle(.secondary)
            }
            if let snapshot = model.displaySnapshot, !snapshot.windows.isEmpty {
                VStack(spacing: 6) {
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
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(window.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(window.displayName)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.accentColor)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                    Text("\(QuotaSnapshot.format(percent: window.remainingPercent))%")
                        .font(.system(size: 13, weight: .semibold))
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
                Text(QuotaPanelPresentation.resetText(until: window.resetsAt))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(QuotaMetricButtonStyle(selected: selected))
        .help("\(Self.dateFormatter.string(from: window.resetsAt)) 重置 · 点击同步切换菜单栏和趋势")
        .accessibilityValue(selected ? "菜单栏和趋势当前显示此窗口" : "")
    }

    private var creditsSection: some View {
        Button {
            model.selectMetric(id: AppModel.creditsMetricID)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Credits")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.accentColor)
                    .opacity(model.isDisplayingCredits ? 1 : 0)
                    .accessibilityHidden(true)
                Text(QuotaPanelPresentation.creditsText(model.displaySnapshot?.credits))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(QuotaMetricButtonStyle(selected: model.isDisplayingCredits))
        .disabled(model.displaySnapshot?.credits == nil)
        .help("Credits 不代表特定货币；点击同步切换菜单栏和趋势")
        .accessibilityValue(model.isDisplayingCredits ? "菜单栏和趋势当前显示 Credits" : "")
    }

    private var resetCreditsSection: some View {
        panelCard {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("额度重置券").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if let credits = model.displaySnapshot?.resetCredits {
                    Text("\(credits.availableCount) 张可用")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if !credits.credits.isEmpty {
                        Button(isShowingResetCredits ? "收起" : "详情") {
                            isShowingResetCredits.toggle()
                        }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("展开或收起全部已返回券的详情；仅展示，不会使用重置券")
                    }
                }
            }
            if let credits = model.displaySnapshot?.resetCredits {
                ForEach(Array(credits.credits.enumerated()), id: \.offset) { index, credit in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(credit.title ?? "重置券 \(index + 1)")
                                .lineLimit(isShowingResetCredits ? nil : 1)
                                .truncationMode(.middle)
                                .help(credit.title ?? "重置券 \(index + 1)")
                            Spacer(minLength: 0)
                            Text(credit.expiresAt.map {
                                "\($0.formatted(.dateTime.month(.twoDigits).day(.twoDigits))) 到期"
                            } ?? "未返回到期时间")
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        }
                        if isShowingResetCredits {
                            if let description = credit.description, !description.isEmpty {
                                Text(description)
                            }
                            Text("发放：\(Self.dateFormatter.string(from: credit.grantedAt))")
                            Text(credit.expiresAt.map { "到期：\(Self.dateFormatter.string(from: $0))" } ?? "未返回到期时间")
                        }
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                if let notice = QuotaPanelPresentation.resetCreditCoverageText(credits) {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("未返回重置券信息")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tibo 的重置动态

    private static let feedEventDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    @ViewBuilder
    private var tiboResetFeedSection: some View {
        panelCard {
            VStack(alignment: .leading, spacing: 8) {
                tiboFeedHeader
                if let feed = model.resetFeed {
                    tiboFeedUpcoming(feed)
                    tiboFeedStats(feed)
                    tiboFeedEventList(feed)
                    tiboFeedFooter(feed)
                } else if let error = model.resetFeedErrorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text("暂时无法获取动态")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("重试") { model.fetchResetFeed(force: true) }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                        Text(error)
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .frame(maxWidth: 110)
                    }
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在读取 Tibo 动态…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var tiboFeedHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Tibo 的重置动态")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                // 旧数据展示中时新一次刷新失败：不替换内容，只在头部轻提示。
                if model.resetFeed != nil, model.resetFeedErrorMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                        .help("本次刷新失败，展示的是上次获取的动态")
                }
                if let fetchedAt = model.resetFeedFetchedAt {
                    Text("\(Self.timeAgo(fetchedAt))更新")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                Button {
                    model.fetchResetFeed(force: true)
                } label: {
                    ZStack {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                            .opacity(model.isLoadingResetFeed ? 0 : 1)
                        if model.isLoadingResetFeed {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(model.isLoadingResetFeed)
                .foregroundStyle(.secondary)
                .help("手动刷新动态")
            }
            Text("AIHOT 聚合 Tibo（@thsottiaux）的 X 原帖")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
    }

    /// 下一次预告高亮卡；没有预告时给安静的空态，过期预告单独提示“待确认”。
    @ViewBuilder
    private func tiboFeedUpcoming(_ feed: ResetFeedResponse) -> some View {
        let upcoming = feed.upcomingEvents()
        // 仅 48 小时内刚过期的预告值得提醒；更早的未更新预告只留在列表里。
        let recentOverdue = feed.overdueAnnouncedEvents(withinHours: 48)
        if let next = upcoming.first {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: next.type.iconName)
                        .font(.caption2)
                        .foregroundStyle(.tint)
                    Text(next.upcomingHeadline)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                    Spacer(minLength: 0)
                    Text("预告")
                        .font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(.tint.opacity(0.15)))
                        .foregroundStyle(.tint)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(next.schedule?.label ?? "时间待确认")
                        .font(.system(size: 13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    if let countdown = next.countdownText() {
                        Text(countdown)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tint)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                if let scope = next.scopeText {
                    Text("适用：\(scope)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let post = next.latestPost, let text = post.text, !text.isEmpty {
                    Text(text)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let url = post.url {
                        tiboFeedLinkButton(url, label: post.stage.map { "\($0)原帖" } ?? "原帖")
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.08)))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.8)
            )
        } else if recentOverdue.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: "moon.zzz")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text("近期没有重置预告")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 4) {
                Image(systemName: "hourglass")
                    .font(.system(size: 10))
                Text(recentOverdue.count > 1
                     ? "\(recentOverdue.count) 条预告时间窗刚过，等待 Tibo 确认"
                     : "预告时间窗刚过，等待 Tibo 确认")
                    .lineLimit(2)
            }
            .font(.caption2)
            .foregroundStyle(.orange.opacity(0.9))
        }
    }

    private func tiboFeedStats(_ feed: ResetFeedResponse) -> some View {
        let stats = feed.stats(within: 30)
        return HStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: 9))
            Text("近 30 天")
            Text("全员重置 \(stats.directResets) 次")
            Text("·").foregroundStyle(.tertiary)
            Text("发放重置卡 \(stats.resetCredits) 次")
            Spacer(minLength: 0)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    /// 最近动态列表：置顶预告不再重复出现；默认 5 条，可展开全部。
    @ViewBuilder
    private func tiboFeedEventList(_ feed: ResetFeedResponse) -> some View {
        let upcomingIDs = Set(feed.upcomingEvents().map(\.id))
        let limit = isShowingAllFeedEvents ? max(feed.events.count, 1) : 5
        let events = feed.recentEvents(limit: limit)
            .filter { !upcomingIDs.contains($0.id) }
        VStack(alignment: .leading, spacing: 7) {
            ForEach(events) { event in
                tiboFeedEventRow(event)
            }
        }
        if feed.events.count > 5 {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isShowingAllFeedEvents.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    Text(isShowingAllFeedEvents ? "收起动态" : "显示全部 \(feed.events.count) 条动态")
                    Image(systemName: isShowingAllFeedEvents ? "chevron.up" : "chevron.down")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
    }

    @ViewBuilder
    private func tiboFeedEventRow(_ event: ResetEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: event.type.iconName)
                    .font(.system(size: 10))
                    .foregroundStyle(event.type == .resetCredit ? .teal : .indigo)
                Text(event.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if event.status == .announced {
                    Text("待确认")
                        .font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 4).padding(.vertical, 0.5)
                        .background(Capsule().fill(.orange.opacity(0.15)))
                        .foregroundStyle(.orange)
                        .fixedSize()
                } else if event.type == .resetCredit,
                          event.confirmationBasis == "receipt_review" {
                    Text("回执核对")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                Spacer(minLength: 4)
                Text(tiboFeedEventTimeText(event))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let scope = event.scopeText {
                Text(scope)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            if let post = event.latestPost, let text = post.text, !text.isEmpty {
                Text(text)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = post.url {
                    tiboFeedLinkButton(url, label: "原帖")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func tiboFeedEventTimeText(_ event: ResetEvent) -> String {
        if event.status == .confirmed {
            if let confirmedAt = event.confirmedAt {
                return Self.feedEventDateFormatter.string(from: confirmedAt)
            }
            if let date = event.displayDate {
                return Self.feedEventDateFormatter.string(from: date)
            }
            return event.occurredOn ?? "时间未确认"
        }
        // 预告：优先用接口预格式化的北京时间说明；已过期的预告仍保留原计划时间。
        if let label = event.schedule?.label { return label }
        if let date = event.schedule?.from {
            return "预计 " + Self.feedEventDateFormatter.string(from: date)
        }
        return "时间待确认"
    }

    private func tiboFeedLinkButton(_ url: URL, label: String) -> some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8))
                Text(label)
            }
            .font(.system(size: 10))
            .foregroundStyle(.tint.opacity(0.85))
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private func tiboFeedFooter(_ feed: ResetFeedResponse) -> some View {
        HStack(spacing: 8) {
            Button {
                NSWorkspace.shared.open(ResetFeedProvider.calendarURL)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "safari")
                        .font(.system(size: 9))
                    Text("AIHOT 重置日历")
                }
                .font(.caption2)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(.tint)
            Spacer(minLength: 0)
            Group {
                if let checkedAt = feed.checkedAt {
                    Text("源站检查于 \(Self.timeAgo(checkedAt))")
                } else {
                    Text("第三方聚合，预告非官方承诺")
                }
            }
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
    }

    private var trendSection: some View {
        // 选点状态和标题读数留在图表子视图内，不因移动指针重建整个额度面板。
        CompactTrendChart(
            points: compactTrendPoints,
            kind: model.isDisplayingCredits ? .credits : .percent,
            title: "\(model.isDisplayingCredits ? "Credits" : (model.displayWindow?.displayName ?? "额度"))趋势",
            days: model.compactTrendDays,
            selectDays: { model.setCompactTrendDays($0) }
        )
        .equatable()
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

            // 网络诊断工具：绿=已验证可达，橙=网络请求/目标探测失败，灰=未确认。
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
    /// 可达性与登录状态分开；橙色不直接意味着代理节点故障。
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
                        Toggle("显示 Tibo 的重置动态", isOn: $model.showTiboResetFeed)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        Text("面板展示 AIHOT 聚合的 Tibo 重置预告与发卡动态（匿名只读接口），关闭后不再请求该接口。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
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
        }
        .frame(maxHeight: .infinity)
        .background(NativeFocusRingSuppression())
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
        openHistory()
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
                        .fill(selected && isEnabled ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(selected && isEnabled ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.06), lineWidth: 0.5)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.08 : hovered ? 0.03 : 0))
                        }
                }
                .onHover { hovered = $0 }
        }
    }
}
