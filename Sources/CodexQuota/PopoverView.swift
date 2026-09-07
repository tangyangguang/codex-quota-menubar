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
        .padding(20)
        .frame(width: 360)
        // 浮层每次打开都会触发 onAppear（面板关闭后内容视图保活、不重建），
        // 在此复位：下次打开回到默认额度面板，而不是停在设置页。
        .onAppear {
            isShowingSettings = false
            isShowingErrorDetails = false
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
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            identityStatusCard
            metricSelectionSection
            bigQuota
            windowOverviewSection
            trendSection
            Divider()
            footer
        }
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
                ScrollView(.horizontal, showsIndicators: false) {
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
                    .padding(.horizontal, 1)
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
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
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
        .frame(minWidth: 64)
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
                        Text(window.displayName)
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

    @ViewBuilder
    private var trendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(model.isDisplayingCredits ? "Credits 趋势" : "趋势")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .tracking(0.5)
                compactRangePicker
                Spacer()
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

                    Text("设置 · v\(AppVersionInfo.current.version)")
                        .font(.headline)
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

                settingsSection(title: "版本信息") {
                    let version = AppVersionInfo.current
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        GridRow {
                            Text("应用版本").foregroundStyle(.secondary)
                            Text(version.versionText)
                                .monospacedDigit()
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("代码版本").foregroundStyle(.secondary)
                            Text(version.revisionText)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        if let buildDate = version.buildDate {
                            GridRow {
                                Text("构建时间").foregroundStyle(.secondary)
                                Text(buildDate)
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .font(.caption)
                    Text("代码版本与仓库提交号一致时，即为对应提交构建出的程序。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxHeight: 520)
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

    private static func metricSelectionTitle(_ window: RateWindow, among windows: [RateWindow]) -> String {
        // 主额度只显周期；模型桶显“模型·周期”。重名（多桶缩写冲突）时回退完整名称。
        let title = window.cardTitle
        let hasDuplicate = windows.filter { $0.cardTitle == title }.count > 1
        return hasDuplicate ? window.displayName : title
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
