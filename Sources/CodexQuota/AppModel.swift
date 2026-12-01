import AppKit
import Foundation
import Observation
import ServiceManagement

/// 自动刷新间隔的可选项（秒）。默认 30 秒。
enum RefreshInterval: Int, CaseIterable, Identifiable {
    case thirtySeconds = 30
    case oneMinute = 60
    case twoMinutes = 120
    case threeMinutes = 180
    case fiveMinutes = 300

    static let `default`: RefreshInterval = .thirtySeconds

    var id: Int { rawValue }

    var seconds: TimeInterval { TimeInterval(rawValue) }

    var label: String {
        switch self {
        case .thirtySeconds: return "30 秒"
        case .oneMinute: return "1 分钟"
        case .twoMinutes: return "2 分钟"
        case .threeMinutes: return "3 分钟"
        case .fiveMinutes: return "5 分钟"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    private(set) var snapshot: QuotaSnapshot?
    /// 最近一次由 app-server（实时数据源）返回的快照。
    /// 即便后续刷新失败，菜单栏与面板也继续展示这个值，而不是回退到"未"；
    /// 这能避免两种体验问题：
    /// 1. 数字在视野里反复跳成"未"，观感很别扭；
    /// 2. 旧实现曾在 app-server 失败时静默回退到本地会话日志里的旧数字（来源是 .sessionLog），
    ///    视觉上看就像数字突然跳大，误导用户。
    /// sessionLog 数据**不会**写进这个字段，保留 app-server 的可信语义。
    private(set) var lastReliableSnapshot: QuotaSnapshot?
    /// 离线/刷新失败时从历史库还原的最近一次快照（非实时，界面标注数据时间）。
    private(set) var restoredSnapshot: QuotaSnapshot?
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
    /// 错误归类（决定提示与按钮）。认证错误需后台探测后才定值，探测中为 nil。
    private(set) var errorKind: QuotaErrorKind?
    /// 认证错误后正在探测认证服务可达性（区分网络问题与真登录失效）。
    private(set) var authCheckInProgress = false
    /// 详情弹窗里的连接诊断报告与运行状态。
    private(set) var connectionReport: ConnectionReport?
    private(set) var isRunningConnectionTest = false
    @ObservationIgnored private var connectionTestGeneration = 0
    /// 网络是否可达 OpenAI：由每次刷新结果与诊断结论驱动，供底部圆点显示。
    /// nil = 还未知（启动首轮刷新前，灰色）；true/false = 绿/橙。
    private(set) var networkReachable: Bool?
    @ObservationIgnored private var authCheckGeneration = 0
    private(set) var installations: [CodexInstallation]
    private(set) var isInspectingInstallations = false
    private(set) var historyStreams: [HistoryStream] = []
    private(set) var historyPoints: [HistoryPoint] = []
    private(set) var historyResetObservations: [ResetObservation] = []
    private(set) var historyRawSamples: [RawHistorySample] = []
    private(set) var historyCoverage = HistoryCoverage(
        snapshotCount: 0,
        sampleCount: 0,
        firstObservedAt: nil,
        lastObservedAt: nil,
        maximumGap: 0
    )
    private(set) var historyRawHasMore = false
    private(set) var creditsHistoryPoints: [CreditsHistoryPoint] = []
    private(set) var creditsHistoryRawSamples: [CreditsHistoryPoint] = []
    private(set) var creditsHistoryCoverage = HistoryCoverage(
        snapshotCount: 0,
        sampleCount: 0,
        firstObservedAt: nil,
        lastObservedAt: nil,
        maximumGap: 0
    )
    private(set) var creditsHistoryRawHasMore = false
    private(set) var requestedHistoryDataKind: HistoryDataKind = .windows
    private(set) var historyNavigationRevision = 0
    private(set) var recentHistoryPoints: [HistoryPoint] = []
    private(set) var recentCreditsPoints: [CreditsHistoryPoint] = []
    /// nil 表示继续按窗口偏好自动选择；`credits` 或 streamID 表示用户明确选择的菜单栏指标。
    private(set) var selectedMetricID: String?
    /// 浮层紧凑趋势的时间范围：1 = 24 小时，7 = 7 天。默认 7 天，用户选择后持久化。
    private(set) var compactTrendDays = 7
    private(set) var historyDatabaseSizeBytes: Int64 = 0
    private(set) var historyErrorMessage: String?
    private(set) var isLoadingHistory = false
    private(set) var historyRevision = 0
    /// 下一次自动刷新的计划时刻（休眠/暂停时为 nil）。UI 直接展示，不再用
    /// observedAt + 间隔倒推——刷新持续失败时倒推值会停在过去。
    private(set) var nextScheduledRefreshAt: Date?

    // MARK: 套餐有效期（ChatGPT 内部只读接口）
    private(set) var planSubscription: PlanSubscription?
    private(set) var planSubscriptionErrorMessage: String?
    private(set) var isLoadingPlanSubscription = false
    @ObservationIgnored private var planSubscriptionAccountID: String?
    @ObservationIgnored private var planSubscriptionGeneration = 0
    @ObservationIgnored private var planSubscriptionLastAttempt: [String: Date] = [:]
    @ObservationIgnored private var planSubscriptionRequestsInFlight: Set<String> = []
    static let planSubscriptionMinimumInterval: TimeInterval = 60 * 60

    // MARK: Tibo 重置动态（第三方聚合，与本机 Codex 账号无关）
    private(set) var resetFeed: ResetFeedResponse?
    /// 本机本次成功拿到动态（含 304）的时间，用于显示更新时间。
    private(set) var resetFeedFetchedAt: Date?
    private(set) var resetFeedErrorMessage: String?
    private(set) var isLoadingResetFeed = false
    @ObservationIgnored private var lastResetFeedFetchAt: Date?
    @ObservationIgnored private var resetFeedETag: String?
    @ObservationIgnored private var resetFeedGeneration = 0
    /// Tibo 动态拉取的最小间隔；接口自身缓存 60 秒，更频繁请求只会拿到同样内容。
    static let resetFeedMinimumInterval: TimeInterval = 60

    /// 是否在面板中展示 Tibo 重置动态；默认开启，关闭后不发起任何相关请求。
    var showTiboResetFeed: Bool {
        didSet {
            guard oldValue != showTiboResetFeed else { return }
            defaults.set(showTiboResetFeed, forKey: Self.showTiboResetFeedDefaultsKey)
            if showTiboResetFeed {
                fetchResetFeed(force: true)
            }
        }
    }

    private let provider: any QuotaProviding
    private let planSubscriptionProvider: any PlanSubscriptionProviding
    private let resetFeedProvider: any ResetFeedProviding
    private let diagnoseConnection: ConnectionDiagnosticRunner
    private let defaults: UserDefaults
    /// 历史数据库在后台 actor 上异步打开（迁移可能扫全表，不能堵主线程）；
    /// 打开完成前的刷新会跳过历史记录，不影响额度展示。
    @ObservationIgnored private var historyStore: QuotaHistoryStore?
    @ObservationIgnored private var didBootstrapHistoryStore = false
    @ObservationIgnored private var automaticRefreshTimer: DispatchSourceTimer?
    @ObservationIgnored private var historyRawCursor: RawHistoryCursor?
    @ObservationIgnored private var creditsHistoryRawCursor: RawHistoryCursor?
    @ObservationIgnored private var automaticRefreshActivity: NSObjectProtocol?
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var refreshRequestedWhileBusy = false
    /// 忙时补发的那一轮是否需要强制刷新套餐有效期（手动刷新在途时被合并的场景）。
    @ObservationIgnored private var refreshRequestedWhileBusyForce = false
    @ObservationIgnored private var didRegisterSleepWakeObservers = false
    @ObservationIgnored private var metricSelectionAccountKey: String?
    /// 历史加载代际计数：快速切换范围/账号时，过期任务的结果不得写回界面。
    @ObservationIgnored private var historyLoadGeneration = 0
    /// 最近一次历史加载对应的范围与账号；相同则自动刷新不重置 raw 分页。
    @ObservationIgnored private var loadedHistoryRange: HistoryRange?
    @ObservationIgnored private var loadedHistoryAccountKey: String?

    private static let emptyHistoryCoverage = HistoryCoverage(
        snapshotCount: 0,
        sampleCount: 0,
        firstObservedAt: nil,
        lastObservedAt: nil,
        maximumGap: 0
    )
    private static let refreshIntervalDefaultsKey = "refreshIntervalSeconds"
    private static let selectedInstallationDefaultsKey = "selectedCodexExecutable"
    private static let lastHistoryAccountKeyDefaultsKey = "lastHistoryAccountKey"
    private static let hideAccountEmailDefaultsKey = "hideAccountEmail"
    private static let metricSelectionsDefaultsKey = "menuBarMetricSelectionsByAccount"
    private static let compactTrendDaysDefaultsKey = "compactTrendDays"
    private static let showTiboResetFeedDefaultsKey = "showTiboResetFeed"
    static let creditsMetricID = "credits"

    /// 当前自动刷新间隔。修改后会持久化并重建定时器。
    var refreshInterval: RefreshInterval {
        didSet {
            guard oldValue != refreshInterval else { return }
            defaults.set(refreshInterval.rawValue, forKey: Self.refreshIntervalDefaultsKey)
            restartAutomaticRefresh()
        }
    }

    /// 当前选中的安装（账号）。切换后清空上一账号的缓存，避免把 A 的数字显示给 B。
    var selectedInstallationID: String {
        didSet {
            guard oldValue != selectedInstallationID else { return }
            if selectedInstallationID.isEmpty {
                defaults.removeObject(forKey: Self.selectedInstallationDefaultsKey)
            } else {
                defaults.set(
                    selectedInstallationID,
                    forKey: Self.selectedInstallationDefaultsKey
                )
            }
            // 切账号后清掉上一账号的全部快照和历史视图，避免短暂混显。
            defaults.removeObject(forKey: Self.lastHistoryAccountKeyDefaultsKey)
            snapshot = nil
            lastReliableSnapshot = nil
            restoredSnapshot = nil
            errorMessage = nil
            errorKind = nil
            connectionReport = nil
            connectionTestGeneration += 1
            isRunningConnectionTest = false
            networkReachable = nil
            authCheckInProgress = false
            authCheckGeneration += 1
            historyStreams = []
            historyPoints = []
            historyResetObservations = []
            historyRawSamples = []
            historyRawCursor = nil
            historyRawHasMore = false
            historyCoverage = Self.emptyHistoryCoverage
            creditsHistoryPoints = []
            creditsHistoryRawSamples = []
            creditsHistoryRawCursor = nil
            creditsHistoryRawHasMore = false
            creditsHistoryCoverage = Self.emptyHistoryCoverage
            recentHistoryPoints = []
            recentCreditsPoints = []
            selectedMetricID = nil
            metricSelectionAccountKey = nil
            resetPlanSubscriptionState()
            loadedHistoryRange = nil
            loadedHistoryAccountKey = nil
            historyLoadGeneration += 1
            refresh()
        }
    }

    /// 切换浮层趋势图的时间范围（24 小时 / 7 天）并立即重新加载；选择持久化。
    func setCompactTrendDays(_ days: Int) {
        guard days == 1 || days == 7, compactTrendDays != days else { return }
        compactTrendDays = days
        defaults.set(days, forKey: Self.compactTrendDaysDefaultsKey)
        reloadRecentHistory()
    }

    /// 是否隐藏账号邮箱等身份信息（录屏分享时用）。
    /// true 时界面用掩码替代邮箱，套餐、登录方式与额度数据照常显示。
    var hideAccountEmail: Bool {
        didSet {
            guard oldValue != hideAccountEmail else { return }
            defaults.set(hideAccountEmail, forKey: Self.hideAccountEmailDefaultsKey)
        }
    }

    /// 开机自动启动开关状态（SMAppService 登录项）。
    private(set) var launchAtLoginEnabled = false
    private(set) var launchAtLoginError: String?

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    init(
        provider: any QuotaProviding = QuotaProvider(),
        defaults: UserDefaults = .standard,
        diagnoseConnection: @escaping ConnectionDiagnosticRunner = { binary, update in
            await ConnectionDiagnostics.runFullReport(codexBinary: binary, onUpdate: update)
        },
        resetFeedProvider: any ResetFeedProviding = ResetFeedProvider(),
        planSubscriptionProvider: any PlanSubscriptionProviding = PlanSubscriptionProvider()
    ) {
        self.provider = provider
        self.planSubscriptionProvider = planSubscriptionProvider
        self.resetFeedProvider = resetFeedProvider
        self.diagnoseConnection = diagnoseConnection
        self.defaults = defaults
        let stored = defaults.integer(forKey: Self.refreshIntervalDefaultsKey)
        refreshInterval = RefreshInterval(rawValue: stored) ?? .default
        installations = QuotaProvider.availableInstallations()
        let storedInstallationID = defaults.string(
            forKey: Self.selectedInstallationDefaultsKey
        ) ?? ""
        // 持久化的选中安装可能已被卸载/移动：启动时校验，失效就回退自动模式，
        // 避免后续刷新一直报“未检测到 Codex”而界面看起来像没选过。
        if !storedInstallationID.isEmpty,
           !FileManager.default.isExecutableFile(atPath: storedInstallationID) {
            defaults.removeObject(forKey: Self.selectedInstallationDefaultsKey)
            selectedInstallationID = ""
        } else {
            selectedInstallationID = storedInstallationID
        }
        hideAccountEmail = defaults.bool(forKey: Self.hideAccountEmailDefaultsKey)
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        let storedTrendDays = defaults.integer(forKey: Self.compactTrendDaysDefaultsKey)
        compactTrendDays = (storedTrendDays == 1 || storedTrendDays == 7) ? storedTrendDays : 7
        // 未设置过时默认为开启；显式关闭后持久化为 false。
        showTiboResetFeed = defaults.object(forKey: Self.showTiboResetFeedDefaultsKey) as? Bool ?? true
        selectedMetricID = nil
    }

    /// 实际用于界面展示的快照：
    /// 优先用本轮刚刚拿到的 `snapshot`；如果当前拿不到或拿到的是本地回退（不可信），
    /// 就继续显示最近一次由 app-server 返回的 `lastReliableSnapshot`。
    /// 仅当两者都为空（首次启动还没拿到任何数据）时才为 nil。
    var displaySnapshot: QuotaSnapshot? {
        if let snapshot, snapshot.source == .appServer { return snapshot }
        return lastReliableSnapshot ?? restoredSnapshot
    }

    /// 当前应展示的窗口：用户在主面板手动选过就用所选；否则按固定优先级
    /// （周 → 月 → 其他长窗口 → 短窗口）自动挑一个。nil 表示"完全没有数据"。
    var displayWindow: RateWindow? {
        guard let snapshot = displaySnapshot else { return nil }
        if let selectedMetricID,
           selectedMetricID != Self.creditsMetricID,
           let selected = snapshot.windows.first(where: { $0.streamID == selectedMetricID }) {
            return selected
        }
        return Self.selectWindow(from: snapshot.windows)
    }

    var isDisplayingCredits: Bool {
        selectedMetricID == Self.creditsMetricID
    }

    var creditsShouldOfferQuickSelection: Bool {
        displaySnapshot?.credits != nil || isDisplayingCredits
    }

    var menuBarMetricText: String {
        if isDisplayingCredits {
            guard let credits = displaySnapshot?.credits else { return "--" }
            if credits.unlimited { return "∞" }
            return credits.numericBalance.map { QuotaSnapshot.format(percent: $0) } ?? "--"
        }
        guard let window = displayWindow else { return "--" }
        return "\(QuotaSnapshot.format(percent: window.remainingPercent))%"
    }

    var menuBarAccessibilityText: String {
        if isDisplayingCredits {
            return "Credits \(displaySnapshot?.credits?.displayText ?? "未返回")"
        }
        guard let window = displayWindow else { return "额度未返回" }
        return "\(window.displayName)剩余 \(QuotaSnapshot.format(percent: window.remainingPercent))%"
    }

    func selectMetric(id: String) {
        let canSelectCredits = id == Self.creditsMetricID && displaySnapshot?.credits != nil
        let canSelectWindow = displaySnapshot?.windows.contains(where: { $0.streamID == id }) == true
        guard canSelectCredits || canSelectWindow else { return }
        selectedMetricID = id
        persistMetricSelection()
        reloadRecentHistory()
    }

    /// 是否在用陈旧数据展示（当前轮次刷新失败/未取到，只能显示上次成功的值）。
    var isShowingStaleData: Bool {
        displaySnapshot != nil && snapshot?.source != .appServer
    }

    var menuBarText: String { menuBarMetricText }

    /// 菜单栏统一入口：refresher 失败时也保留最近一次可信数字，而不是强行显示"未"，
    /// 避免"成功 → 失败 → 成功"的 30 秒周期里数字在数字和"未"之间来回跳。
    var menuBarLiveText: String { menuBarText }

    var hasDataWarning: Bool {
        // 当前轮次没拿到新数据、或者回退到了本地会话，都提醒一下用户：
        // 菜单栏上的数字是"上次成功的值"，不是"现在这一刻的值"。
        if errorMessage != nil { return true }
        if let snapshot, snapshot.source == .sessionLog { return true }
        if isShowingStaleData { return true }
        return false
    }

    /// 从一组窗口里按固定优先级选一个：周 → 月 → 其他长窗口 → 短窗口。
    /// 标记 nonisolated 是为了让测试（不在 MainActor 上）也能同步调用。
    nonisolated static func selectWindow(from windows: [RateWindow]) -> RateWindow? {
        guard !windows.isEmpty else { return nil }
        for kind in [RateWindowKind.weekly, .monthly, .other, .short] {
            if let window = windows.first(where: { $0.kind == kind }) { return window }
        }
        return windows.first
    }

    /// 拉取最新额度。
    /// - Parameter forcePlanSubscription: 顶部手动刷新传 true，跳过套餐有效期的 1 小时
    ///   节流，确保换套餐/续费后立即拿到最新的有效期；自动刷新等常规路径保持节流不变。
    func refresh(forcePlanSubscription: Bool = false) {
        guard !isRefreshing else {
            // 用户刚切换账号或主动打开面板时，不应因为上一轮尚未结束而丢掉刷新。
            refreshRequestedWhileBusy = true
            // 只要被合并的请求里有一次是手动强制刷新，补发轮次就按强制处理。
            refreshRequestedWhileBusyForce = refreshRequestedWhileBusyForce || forcePlanSubscription
            return
        }
        isRefreshing = true
        // activity 只在请求进行期间持有（最长约 8 秒超时），避免全天抑制 App Nap
        // 带来的持续能耗；定时器本身用 DispatchSource，休眠由睡眠通知处理。
        beginAutomaticRefreshActivity()
        Task {
            // 无论请求成功、失败还是因账号切换被丢弃，都必须释放刷新状态并补发忙时请求。
            // 否则 guard 提前返回会让 isRefreshing 永久停在 true。
            defer {
                isRefreshing = false
                endAutomaticRefreshActivity()
                if refreshRequestedWhileBusy {
                    refreshRequestedWhileBusy = false
                    let pendingForce = refreshRequestedWhileBusyForce
                    refreshRequestedWhileBusyForce = false
                    refresh(forcePlanSubscription: pendingForce)
                }
            }
            // 请求在途时用户可能切换账号：记录发起时的选择，结果写回前校验，
            // 避免旧账号快照短暂覆盖新账号界面（busy 补发的新轮次会接管）。
            let requestedInstallation = selectedInstallationID
            let accountMatches: () -> Bool = {
                self.selectedInstallationID == requestedInstallation
            }
            do {
                let value = try await provider.fetch(
                    preferredExecutable: requestedInstallation.isEmpty ? nil : requestedInstallation
                )
                guard accountMatches() else { return }
                snapshot = value
                mergeInstallation(from: value)
                synchronizePlanSubscription(with: value.installation)
                refreshPlanSubscriptionIfNeeded(
                    for: value.installation,
                    force: forcePlanSubscription
                )
                restoreMetricSelectionIfNeeded(for: value)
                // 只有 app-server 实时数据才记为“可信”，用于失败时回退显示。
                // sessionLog 路径不污染 lastReliableSnapshot。
                if value.source == .appServer {
                    lastReliableSnapshot = value
                    recordHistory(value)
                }
                // app-server 成功时 isStale==false，此处 errorMessage 一定为 nil。
                // sessionLog 已不再走这条路径，保留判断仅作防御。
                errorMessage = value.isStale ? "本地记录已陈旧" : nil
                errorKind = value.isStale ? .other : nil
                authCheckInProgress = false
                // app-server 成功即证明网络可达 OpenAI。
                if value.source == .appServer {
                    networkReachable = true
                }
            } catch {
                guard accountMatches() else { return }
                handleRefreshError(error)
            }
        }
    }

    /// 刷新失败：记录错误并归类。认证类错误先后台探测认证服务——
    /// 代理/VPN 连不上 auth.openai.com 时令牌刷新也会报 authentication required，
    /// 此时应判为网络问题而非登录失效。
    private func handleRefreshError(_ error: Error) {
        let message = error.localizedDescription
        errorMessage = message
        // 保留带时间的诊断证据；额度刷新失败并不代表又开始了一次诊断。
        let classified = QuotaError.classify(message: message)
        guard classified == .auth else {
            errorKind = classified
            authCheckInProgress = false
            // 网络类错误立即标记不可达；其他错误不改网络状态。
            if classified == .network { networkReachable = false }
            return
        }
        // 认证错误：探测中先不定类，网络不可达→network，可达→真正需要登录。
        authCheckInProgress = true
        errorKind = nil
        authCheckGeneration += 1
        let generation = authCheckGeneration
        Task {
            let reachable = await ConnectionDiagnostics.authenticationServerReachable()
            // 探测期间若已刷新成功或开启了新一轮探测，丢弃本次结果。
            guard generation == self.authCheckGeneration,
                  self.errorMessage != nil else { return }
            self.authCheckInProgress = false
            self.errorKind = ConnectionDiagnostics.authenticationFailureKind(
                authenticationServerReachable: reachable
            )
            // 认证错误下：认证服务可达说明网络正常（只是登录态问题），不可达则是网络问题。
            self.networkReachable = reachable
        }
    }

    /// 网络诊断：立即给骨架报告，随后流式逐项填充。
    /// - Parameter andRefreshQuotaOnHealthy: 用户手动“重新检测”时传 true，
    ///   目标站点均有响应且本机确认已登录后顺带刷新额度；自动检测不触发。
    func testConnection(andRefreshQuotaOnHealthy: Bool = false) {
        guard !isRunningConnectionTest else { return }
        isRunningConnectionTest = true
        connectionTestGeneration += 1
        let generation = connectionTestGeneration
        connectionReport = ConnectionDiagnostics.skeletonReport()
        let binary = currentCodexBinary
        Task {
            let final = await diagnoseConnection(binary) { partial in
                await MainActor.run {
                    guard self.connectionTestGeneration == generation else { return }
                    self.connectionReport = partial
                }
            }
            guard self.connectionTestGeneration == generation else { return }
            self.connectionReport = final
            self.isRunningConnectionTest = false
            // Reachability is independent of whether login status was known or confirmed.
            self.networkReachable = final.serviceReachable
            // Do not issue a quota request when the local CLI is known to be logged out or unconfirmed.
            if andRefreshQuotaOnHealthy && final.verdict == .ok {
                self.refresh()
            }
        }
    }

    private var currentCodexBinary: String? {
        let selected = selectedInstallationID
        if !selected.isEmpty, FileManager.default.isExecutableFile(atPath: selected) {
            return selected
        }
        if let path = displaySnapshot?.installation?.path, !path.isEmpty { return path }
        return QuotaProvider.availableInstallations().first?.path
    }

    var currentHistoryAccountKey: String? {
        // 实时快照带真实安装路径，可据此计算账号键；离线还原的快照 path 为空，
        // 必须回退到持久化的账号键，否则取不到历史数据。
        if let installation = displaySnapshot?.installation, !installation.path.isEmpty {
            return HistoryAccountKey.make(for: installation)
        }
        // 即使本次启动暂时离线，也允许查看上次成功账号已经落盘的历史。
        return defaults.string(forKey: Self.lastHistoryAccountKeyDefaultsKey)
    }

    var historyDatabaseSizeText: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: historyDatabaseSizeBytes)
    }

    var historyChartIsSampled: Bool {
        historyCoverage.sampleCount > historyPoints.count
    }

    var creditsHistoryChartIsSampled: Bool {
        creditsHistoryCoverage.sampleCount > creditsHistoryPoints.count
    }

    func requestHistory(_ kind: HistoryDataKind) {
        requestedHistoryDataKind = kind
        historyNavigationRevision += 1
    }

    func loadHistory(range: HistoryRange) async {
        historyLoadGeneration += 1
        let generation = historyLoadGeneration
        guard let historyStore, let accountKey = currentHistoryAccountKey else {
            historyStreams = []
            historyPoints = []
            historyResetObservations = []
            historyRawSamples = []
            historyRawCursor = nil
            historyRawHasMore = false
            historyCoverage = Self.emptyHistoryCoverage
            creditsHistoryPoints = []
            creditsHistoryRawSamples = []
            creditsHistoryRawCursor = nil
            creditsHistoryRawHasMore = false
            creditsHistoryCoverage = Self.emptyHistoryCoverage
            loadedHistoryRange = nil
            loadedHistoryAccountKey = nil
            return
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        // 同范围同账号的自动刷新（每 30 秒）只更新图表，不重置用户翻页的原始记录；
        // 切范围、切账号后的加载才重新取第一页。
        let preserveRawPages = loadedHistoryRange == range
            && loadedHistoryAccountKey == accountKey
        do {
            let now = Date()
            let earliest = try await historyStore.earliestDate(accountKey: accountKey)
            let start = range.startDate(now: now, earliest: earliest)
            let streams = try await historyStore.streams(accountKey: accountKey)
            let coverage = try await historyStore.coverage(
                accountKey: accountKey,
                since: start,
                until: now
            )
            let points = try await historyStore.points(
                accountKey: accountKey,
                since: start,
                until: now,
                maximumPointsPerStream: range.maximumChartPointsPerStream
            )
            let resetObservations = try await historyStore.resetObservations(
                accountKey: accountKey,
                since: start,
                until: now
            )
            let rawPage = preserveRawPages ? nil : try await historyStore.rawSamples(
                accountKey: accountKey,
                since: start,
                until: now,
                limit: 300
            )
            let creditsCoverage = try await historyStore.creditsCoverage(
                accountKey: accountKey,
                since: start,
                until: now
            )
            let creditsPoints = try await historyStore.creditsPoints(
                accountKey: accountKey,
                since: start,
                until: now,
                maximumPoints: range.maximumChartPointsPerStream
            )
            let creditsRawPage = preserveRawPages ? nil : try await historyStore.rawCreditsSamples(
                accountKey: accountKey,
                since: start,
                until: now,
                limit: 300
            )
            let databaseSize = await historyStore.databaseSizeBytes()
            // 所有查询完成后再校验代际：快速切换范围/账号时，过期结果不写回。
            guard generation == historyLoadGeneration else { return }
            historyStreams = streams
            historyCoverage = coverage
            historyPoints = points
            historyResetObservations = resetObservations
            if let rawPage {
                historyRawSamples = rawPage.samples
                historyRawCursor = rawPage.nextCursor
                historyRawHasMore = rawPage.nextCursor != nil
            }
            creditsHistoryCoverage = creditsCoverage
            creditsHistoryPoints = creditsPoints
            if let creditsRawPage {
                creditsHistoryRawSamples = creditsRawPage.samples
                creditsHistoryRawCursor = creditsRawPage.nextCursor
                creditsHistoryRawHasMore = creditsRawPage.nextCursor != nil
            }
            historyDatabaseSizeBytes = databaseSize
            loadedHistoryRange = range
            loadedHistoryAccountKey = accountKey
            historyErrorMessage = nil
        } catch {
            guard generation == historyLoadGeneration else { return }
            historyErrorMessage = error.localizedDescription
        }
    }

    func loadMoreRawHistory(range: HistoryRange) async {
        guard
            let historyStore,
            let accountKey = currentHistoryAccountKey,
            let historyRawCursor
        else { return }
        do {
            let now = Date()
            let earliest = try await historyStore.earliestDate(accountKey: accountKey)
            let page = try await historyStore.rawSamples(
                accountKey: accountKey,
                since: range.startDate(now: now, earliest: earliest),
                until: now,
                before: historyRawCursor,
                limit: 300
            )
            // 只按“分页归属”校验：切范围/切账号会使本页失效；而同范围同账号的
            // 自动刷新（preserve 模式）不应作废用户正在翻的页。
            guard loadedHistoryRange == range,
                  loadedHistoryAccountKey == accountKey else { return }
            let existingIDs = Set(historyRawSamples.map(\.id))
            historyRawSamples.append(contentsOf: page.samples.filter { !existingIDs.contains($0.id) })
            self.historyRawCursor = page.nextCursor
            historyRawHasMore = page.nextCursor != nil
            historyErrorMessage = nil
        } catch {
            guard loadedHistoryRange == range,
                  loadedHistoryAccountKey == accountKey else { return }
            historyErrorMessage = error.localizedDescription
        }
    }

    func loadMoreRawCreditsHistory(range: HistoryRange) async {
        guard
            let historyStore,
            let accountKey = currentHistoryAccountKey,
            let creditsHistoryRawCursor
        else { return }
        do {
            let now = Date()
            let earliest = try await historyStore.earliestDate(accountKey: accountKey)
            let page = try await historyStore.rawCreditsSamples(
                accountKey: accountKey,
                since: range.startDate(now: now, earliest: earliest),
                until: now,
                before: creditsHistoryRawCursor,
                limit: 300
            )
            guard loadedHistoryRange == range,
                  loadedHistoryAccountKey == accountKey else { return }
            let existingIDs = Set(creditsHistoryRawSamples.map(\.id))
            creditsHistoryRawSamples.append(contentsOf: page.samples.filter { !existingIDs.contains($0.id) })
            self.creditsHistoryRawCursor = page.nextCursor
            creditsHistoryRawHasMore = page.nextCursor != nil
            historyErrorMessage = nil
        } catch {
            guard loadedHistoryRange == range,
                  loadedHistoryAccountKey == accountKey else { return }
            historyErrorMessage = error.localizedDescription
        }
    }

    func clearCurrentAccountHistory() async {
        guard let historyStore, let accountKey = currentHistoryAccountKey else { return }
        historyLoadGeneration += 1
        loadedHistoryRange = nil
        loadedHistoryAccountKey = nil
        do {
            try await historyStore.clear(accountKey: accountKey)
            historyStreams = []
            historyPoints = []
            historyResetObservations = []
            historyRawSamples = []
            historyRawCursor = nil
            historyRawHasMore = false
            historyCoverage = Self.emptyHistoryCoverage
            creditsHistoryPoints = []
            creditsHistoryRawSamples = []
            creditsHistoryRawCursor = nil
            creditsHistoryRawHasMore = false
            creditsHistoryCoverage = Self.emptyHistoryCoverage
            recentHistoryPoints = []
            recentCreditsPoints = []
            historyDatabaseSizeBytes = await historyStore.databaseSizeBytes()
            historyRevision += 1
            historyErrorMessage = nil
        } catch {
            historyErrorMessage = error.localizedDescription
        }
    }

    private func recordHistory(_ value: QuotaSnapshot) {
        guard let historyStore else {
            // 数据库还在后台打开中：本次跳过记录即可，下一轮刷新会补上，不报错。
            return
        }
        if let installation = value.installation {
            defaults.set(
                HistoryAccountKey.make(for: installation),
                forKey: Self.lastHistoryAccountKeyDefaultsKey
            )
        }
        Task {
            do {
                try await historyStore.record(snapshot: value)
                historyDatabaseSizeBytes = await historyStore.databaseSizeBytes()
                historyRevision += 1
                historyErrorMessage = nil
                await loadRecentHistory()
            } catch {
                historyErrorMessage = error.localizedDescription
            }
        }
    }

    private func reloadRecentHistory() {
        Task { await loadRecentHistory() }
    }

    private func loadRecentHistory() async {
        guard let historyStore, let accountKey = currentHistoryAccountKey else {
            recentHistoryPoints = []
            recentCreditsPoints = []
            return
        }
        do {
            let since = Date().addingTimeInterval(-Double(compactTrendDays) * 24 * 60 * 60)
            // 24 小时约刷新 2880 次，7 天约 2 万次；趋势图只需反映走势，按范围给足预算。
            let maximumPoints = compactTrendDays == 1 ? 180 : 420
            if isDisplayingCredits {
                recentCreditsPoints = try await historyStore.creditsPoints(
                    accountKey: accountKey,
                    since: since,
                    maximumPoints: maximumPoints
                )
                recentHistoryPoints = []
            } else if let streamID = displayWindow?.streamID {
                let values = try await historyStore.points(
                    accountKey: accountKey,
                    since: since,
                    maximumPointsPerStream: maximumPoints
                )
                recentHistoryPoints = values.filter { $0.streamID == streamID }
                recentCreditsPoints = []
            } else {
                recentHistoryPoints = []
                recentCreditsPoints = []
            }
        } catch {
            historyErrorMessage = error.localizedDescription
        }
    }

    private func restoreMetricSelectionIfNeeded(for value: QuotaSnapshot) {
        guard let installation = value.installation else { return }
        let accountKey = HistoryAccountKey.make(for: installation)
        var selections = defaults.dictionary(
            forKey: Self.metricSelectionsDefaultsKey
        ) as? [String: String] ?? [:]
        if metricSelectionAccountKey != accountKey {
            metricSelectionAccountKey = accountKey
            selectedMetricID = selections[accountKey]
        }
        // 每次刷新都重新校验，而不只在切换账号时校验：Credits 或某个桶可能在后续响应中消失。
        // 此时回退到自动窗口，不能在仍有有效额度窗口时让菜单栏长期显示“--”。
        let isValid: Bool
        switch selectedMetricID {
        case nil:
            isValid = true
        case Self.creditsMetricID:
            isValid = value.credits != nil
        case let id?:
            isValid = value.windows.contains { $0.streamID == id }
        }
        guard !isValid else { return }
        selections.removeValue(forKey: accountKey)
        defaults.set(selections, forKey: Self.metricSelectionsDefaultsKey)
        selectedMetricID = nil
    }

    private func persistMetricSelection() {
        guard let accountKey = metricSelectionAccountKey ?? currentHistoryAccountKey else { return }
        var selections = defaults.dictionary(
            forKey: Self.metricSelectionsDefaultsKey
        ) as? [String: String] ?? [:]
        if let selectedMetricID {
            selections[accountKey] = selectedMetricID
        } else {
            selections.removeValue(forKey: accountKey)
        }
        defaults.set(selections, forKey: Self.metricSelectionsDefaultsKey)
    }

    func startAutomaticRefresh() {
        registerSleepWakeObservers()
        guard !isAsleep, automaticRefreshTimer == nil else { return }

        // 先在后台把历史库打开（迁移可能耗时），再启动首轮刷新，避免主线程卡顿。
        Task {
            await bootstrapHistoryStoreIfNeeded()
            refresh()
            fetchResetFeed()
        }
        scheduleAutomaticRefresh()
    }

    private func bootstrapHistoryStoreIfNeeded() async {
        guard !didBootstrapHistoryStore else { return }
        didBootstrapHistoryStore = true
        // actor 的 init 是同步的、在调用方线程执行；用 detached Task 确保
        // SQLite 打开与迁移（可能全表扫描）发生在后台线程，不堵主线程。
        let store = await Task.detached {
            try? QuotaHistoryStore()
        }.value
        historyStore = store
        if let store {
            historyDatabaseSizeBytes = await store.databaseSizeBytes()
            historyErrorMessage = nil
            // 离线/网络失败时也先还原最近一次快照与趋势，界面不至于空白。
            await restoreLastSnapshotAndHistory()
        } else {
            // 打开失败（磁盘/权限/数据库损坏）必须可见，不能让历史功能静默不可用。
            historyErrorMessage = "历史数据库不可用"
        }
    }

    /// 从历史库还原最近一次快照（额度/券/套餐）并加载趋势，
    /// 网络未通前界面先展示已有数据，实时刷新成功后自动覆盖为最新。
    private func restoreLastSnapshotAndHistory() async {
        guard let historyStore,
              let accountKey = defaults.string(
                forKey: Self.lastHistoryAccountKeyDefaultsKey
              )
        else { return }
        if let cached = try? await historyStore.latestSnapshot(accountKey: accountKey) {
            restoredSnapshot = cached
        }
        await loadRecentHistory()
    }

    /// 面板打开：立即刷新拿最新数据，提升打开瞬间的新鲜度。
    func panelDidAppear() {
        guard !isAsleep else { return }
        refresh()
        fetchResetFeed()
    }

    // MARK: 套餐有效期拉取

    private func resetPlanSubscriptionState() {
        planSubscriptionGeneration += 1
        planSubscriptionAccountID = nil
        planSubscription = nil
        planSubscriptionErrorMessage = nil
        isLoadingPlanSubscription = false
    }

    /// 账号身份以 app-server 返回的 ChatGPT account ID 为准；即使可执行路径没变，
    /// 重新登录成另一账号也必须立即清掉旧套餐，且丢弃前一账号的迟到结果。
    private func synchronizePlanSubscription(with installation: CodexInstallation?) {
        let nextAccountID = installation?.accountType == "chatgpt"
            ? installation?.chatgptAccountID
            : nil
        guard nextAccountID != planSubscriptionAccountID else { return }
        planSubscriptionGeneration += 1
        planSubscriptionAccountID = nextAccountID
        planSubscription = nil
        planSubscriptionErrorMessage = nil
        isLoadingPlanSubscription = false
    }

    func retryPlanSubscription() {
        guard let installation = displaySnapshot?.installation,
              installation.chatgptAccountID != nil,
              installation.accountType == "chatgpt"
        else { return }
        refreshPlanSubscriptionIfNeeded(for: installation, force: true)
    }

    /// 拉取套餐有效期。
    /// - Parameter force: 手动刷新/手动重试时为 true，跳过 1 小时节流；
    ///   常规自动刷新为 false，继续受节流保护，避免每 30 秒冲击内部接口。
    ///   在途去重（同账号只允许一个请求）与代际校验对两种路径都生效。
    private func refreshPlanSubscriptionIfNeeded(
        for installation: CodexInstallation?,
        force: Bool
    ) {
        guard installation?.accountType == "chatgpt",
              let accountID = installation?.chatgptAccountID,
              !accountID.isEmpty,
              planSubscriptionAccountID == accountID,
              !planSubscriptionRequestsInFlight.contains(accountID)
        else { return }
        let now = Date()
        if !force,
           let lastAttempt = planSubscriptionLastAttempt[accountID],
           now.timeIntervalSince(lastAttempt) < Self.planSubscriptionMinimumInterval {
            return
        }
        // 失败也从请求尝试时开始节流，避免额度每 30 秒刷新时持续冲击内部接口。
        planSubscriptionLastAttempt[accountID] = now
        planSubscriptionRequestsInFlight.insert(accountID)
        isLoadingPlanSubscription = true
        let generation = planSubscriptionGeneration
        Task {
            defer {
                planSubscriptionRequestsInFlight.remove(accountID)
                if generation == planSubscriptionGeneration,
                   planSubscriptionAccountID == accountID {
                    isLoadingPlanSubscription = false
                }
            }
            do {
                let value = try await planSubscriptionProvider.fetch(accountID: accountID)
                guard generation == planSubscriptionGeneration,
                      planSubscriptionAccountID == accountID,
                      displaySnapshot?.installation?.chatgptAccountID == accountID
                else { return }
                // 成功但缺字段表示服务端明确没有返回，必须清除旧值。
                planSubscription = value
                planSubscriptionErrorMessage = nil
            } catch {
                guard generation == planSubscriptionGeneration,
                      planSubscriptionAccountID == accountID,
                      displaySnapshot?.installation?.chatgptAccountID == accountID
                else { return }
                // 传输/鉴权失败时保留同账号最近一次成功值。
                planSubscriptionErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Tibo 重置动态拉取

    /// 拉取 Tibo 重置动态。该数据来自第三方聚合、与本机 Codex 账号无关：
    /// 切账号不清空；失败时保留上次数据只显示错误；开关关闭时完全不请求。
    /// - Parameter force: 手动刷新或重新开启展示时跳过 60 秒节流。
    func fetchResetFeed(force: Bool = false) {
        guard showTiboResetFeed, !isLoadingResetFeed else { return }
        if !force,
           let lastFetch = lastResetFeedFetchAt,
           Date().timeIntervalSince(lastFetch) < Self.resetFeedMinimumInterval {
            return
        }
        isLoadingResetFeed = true
        resetFeedGeneration += 1
        let generation = resetFeedGeneration
        let etag = resetFeedETag
        Task {
            // 无论成功失败都要解除 loading；仅当代际仍匹配（未被开关切换作废）时复位。
            defer {
                if generation == self.resetFeedGeneration {
                    self.isLoadingResetFeed = false
                }
            }
            do {
                let result = try await resetFeedProvider.fetch(etag: etag)
                // 请求在途时用户关闭了展示开关：丢弃结果。
                guard generation == self.resetFeedGeneration, showTiboResetFeed else { return }
                if case .updated(let feed, let nextETag) = result {
                    resetFeed = feed
                    resetFeedETag = nextETag
                }
                lastResetFeedFetchAt = Date()
                resetFeedFetchedAt = lastResetFeedFetchAt
                resetFeedErrorMessage = nil
            } catch {
                guard generation == self.resetFeedGeneration else { return }
                lastResetFeedFetchAt = Date()
                // 保留已有动态，只把本次失败显示在卡片内；不影响额度数据。
                resetFeedErrorMessage = error.localizedDescription
            }
        }
    }

    /// 仅在用户打开设置时探测各安装对应的账号，不增加平时 30 秒刷新的成本。
    func settingsDidAppear() {
        guard !isInspectingInstallations else { return }
        isInspectingInstallations = true
        Task {
            installations = await provider.inspectInstallations()
            isInspectingInstallations = false
        }
    }

    /// 真正的鉴权失败（额度接口返回 401/认证错误）时的兜底操作：
    /// 后台运行该安装的 codex login 并打开浏览器走完整 OAuth。
    /// CLI 和 ChatGPT 桌面版内置的都是同一个 codex 二进制，均支持 login 子命令。
    /// 重新登录状态：驱动 UI 反馈（浏览器是否已打开、失败原因）。
    enum ReauthStatus: Equatable { case idle, running, failed(String) }
    private(set) var reauthStatus: ReauthStatus = .idle
    @ObservationIgnored private var reauthRunner: ReauthRunner?

    /// 启动 `codex login`（ChatGPT OAuth）：直接后台运行，codex 会打开浏览器并
    /// 起本地回调服务等待授权，不依赖 Terminal 自动化权限。成功后自动刷新。
    func startReauthentication() {
        guard let binary = resolveCodexBinary() else {
            reauthStatus = .failed("未找到可用的 Codex 可执行文件")
            return
        }
        reauthStatus = .running
        let runner = ReauthRunner(binary: binary)
        reauthRunner = runner
        runner.start { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success:
                    self.reauthStatus = .idle
                    self.refresh()
                case .failure(let message):
                    self.reauthStatus = .failed(message)
                }
            }
        }
    }

    /// 查找要登录的 codex 二进制：用户设置所选 → 当前快照安装 → 自动探测的第一个。
    private func resolveCodexBinary() -> String? {
        let selected = selectedInstallationID
        if !selected.isEmpty, FileManager.default.isExecutableFile(atPath: selected) {
            return selected
        }
        if let path = displaySnapshot?.installation?.path,
           FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return QuotaProvider.availableInstallations().first?.path
    }

    private func mergeInstallation(from snapshot: QuotaSnapshot) {
        guard let installation = snapshot.installation else { return }
        if let index = installations.firstIndex(where: { $0.id == installation.id }) {
            installations[index] = installation
        } else {
            installations.append(installation)
        }
    }

    /// 按当前间隔重建定时器（用户切换刷新间隔后调用）。
    func restartAutomaticRefresh() {
        automaticRefreshTimer?.cancel()
        automaticRefreshTimer = nil
        scheduleAutomaticRefresh()
    }

    private func scheduleAutomaticRefresh() {
        guard !isAsleep, automaticRefreshTimer == nil else { return }

        // MenuBarExtra 面板关闭后，普通 RunLoop Timer 可能被 App Nap 大幅延后；
        // DispatchSourceTimer 保证后台定时语义，请求期间再短暂持有 activity。
        let interval = refreshInterval.seconds
        nextScheduledRefreshAt = Date().addingTimeInterval(interval)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + .seconds(refreshInterval.rawValue),
            repeating: .seconds(refreshInterval.rawValue),
            leeway: .seconds(1)
        )
        timer.setEventHandler { [weak self] in
            // 记录本周期的下一次触发时刻，供 UI 显示“下次刷新”。
            self?.nextScheduledRefreshAt = Date().addingTimeInterval(interval)
            self?.refresh()
            // 动态接口自带 60 秒缓存与 ETag，节流/304 后这里的额外成本极小。
            self?.fetchResetFeed()
        }
        automaticRefreshTimer = timer
        timer.resume()
    }

    private func beginAutomaticRefreshActivity() {
        guard automaticRefreshActivity == nil else { return }
        automaticRefreshActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "按用户设置在后台刷新 Codex 额度"
        )
    }

    private func endAutomaticRefreshActivity() {
        guard let activity = automaticRefreshActivity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        automaticRefreshActivity = nil
    }

    // MARK: - 休眠 / 唤醒

    /// 监听系统休眠与唤醒：休眠时停掉定时器，唤醒后立即刷新并恢复。
    private func registerSleepWakeObservers() {
        guard !didRegisterSleepWakeObservers else { return }
        didRegisterSleepWakeObservers = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.pauseAutomaticRefresh() }
        }
        center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeAutomaticRefresh() }
        }
    }

    private func pauseAutomaticRefresh() {
        isAsleep = true
        automaticRefreshTimer?.cancel()
        automaticRefreshTimer = nil
        nextScheduledRefreshAt = nil
        endAutomaticRefreshActivity()
    }

    private func resumeAutomaticRefresh() {
        isAsleep = false
        guard automaticRefreshTimer == nil else { return }
        refresh()
        fetchResetFeed()
        scheduleAutomaticRefresh()
    }
}

/// 后台运行 `codex login` 并收集输出：自动提取 OAuth 授权 URL 用浏览器打开，
/// 进程退出后回调成功/失败。不依赖 Terminal 或自动化权限。
private final class ReauthRunner: @unchecked Sendable {
    enum Outcome { case success, failure(String) }

    private let binary: String
    private let outputLock = NSLock()
    private var output = Data()
    private var didOpenURL = false
    private var process: Process?

    init(binary: String) { self.binary = binary }

    func start(completion: @escaping @Sendable (Outcome) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["login"]
        CodexProcessEnvironment.apply(to: process, executablePath: binary)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            if proc.terminationStatus == 0 {
                completion(.success)
            } else {
                let tail = String(self.snapshotOutput().suffix(300))
                completion(.failure(tail.isEmpty
                    ? "登录失败（退出码 \(proc.terminationStatus)）"
                    : tail))
            }
        }

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.appendOutput(data)
            let text = self.snapshotOutput()
            if !self.didOpenURL, let url = Self.extractAuthURL(from: text) {
                self.didOpenURL = true
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        }

        do {
            try process.run()
            self.process = process
        } catch {
            completion(.failure("无法启动 codex login：\(error.localizedDescription)"))
        }
    }

    private func appendOutput(_ data: Data) {
        outputLock.lock(); output.append(data); outputLock.unlock()
    }

    private func snapshotOutput() -> String {
        outputLock.lock(); defer { outputLock.unlock() }
        return String(decoding: output, as: UTF8.self)
    }

    /// 从输出里提取 OpenAI/ChatGPT 授权 URL（codex 通常会自己打开浏览器，这里双保险）。
    private static func extractAuthURL(from text: String) -> URL? {
        guard let range = text.range(of: "https://[^\\s]+", options: .regularExpression) else { return nil }
        var raw = String(text[range])
        raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,)\"'」。，"))
        guard let url = URL(string: raw), let host = url.host,
              host.contains("openai.com") || host.contains("chatgpt.com") else { return nil }
        return url
    }
}
