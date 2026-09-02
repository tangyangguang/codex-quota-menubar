import AppKit
import Foundation
import Observation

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

/// 用户在面板里选的"显示哪个窗口"。
/// - auto：优先周窗口，其次月/其他长窗口，最后才显示短窗口。
/// - weekly / monthly：只在该 kind 范围内选；找不到就回退到 auto 逻辑并打 warning。
enum WindowPreference: String, CaseIterable, Identifiable {
    case auto
    case weekly
    case monthly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动（推荐）"
        case .weekly: return "周额度"
        case .monthly: return "月额度"
        }
    }

    /// 偏好对应的副标题（一行说明）。
    var hint: String {
        switch self {
        case .auto: return "按账号可用窗口自动选"
        case .weekly: return "只显示 6 – 8 天的窗口"
        case .monthly: return "只显示 28 – 32 天的窗口"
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
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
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
    /// 浮层紧凑趋势的时间范围：1 = 24 小时，7 = 7 天。
    private(set) var compactTrendDays = 1
    private(set) var historyDatabaseSizeBytes: Int64 = 0
    private(set) var historyErrorMessage: String?
    private(set) var isLoadingHistory = false
    private(set) var historyRevision = 0
    /// 下一次自动刷新的计划时刻（休眠/暂停时为 nil）。UI 直接展示，不再用
    /// observedAt + 间隔倒推——刷新持续失败时倒推值会停在过去。
    private(set) var nextScheduledRefreshAt: Date?
    private let provider = QuotaProvider()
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
    @ObservationIgnored private var didRegisterSleepWakeObservers = false
    @ObservationIgnored private var metricSelectionAccountKey: String?
    /// “窗口 0% 自动切 Credits”触发后的临时状态：仅本次运行有效，不写持久化；
    /// 窗口恢复后自动切回，用户手动选择指标时立即取消。
    @ObservationIgnored private var didAutoSwitchToCredits = false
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
    private static let windowPreferenceDefaultsKey = "windowPreference"
    private static let lastHistoryAccountKeyDefaultsKey = "lastHistoryAccountKey"
    private static let hideAccountEmailDefaultsKey = "hideAccountEmail"
    private static let metricSelectionsDefaultsKey = "menuBarMetricSelectionsByAccount"
    private static let autoSwitchToCreditsDefaultsKey = "autoSwitchToCreditsWhenWindowEmpty"
    static let creditsMetricID = "credits"

    /// 当前自动刷新间隔。修改后会持久化并重建定时器。
    var refreshInterval: RefreshInterval {
        didSet {
            guard oldValue != refreshInterval else { return }
            UserDefaults.standard.set(refreshInterval.rawValue, forKey: Self.refreshIntervalDefaultsKey)
            restartAutomaticRefresh()
        }
    }

    /// 当前选中的安装（账号）。切换后清空上一账号的缓存，避免把 A 的数字显示给 B。
    var selectedInstallationID: String {
        didSet {
            guard oldValue != selectedInstallationID else { return }
            if selectedInstallationID.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.selectedInstallationDefaultsKey)
            } else {
                UserDefaults.standard.set(
                    selectedInstallationID,
                    forKey: Self.selectedInstallationDefaultsKey
                )
            }
            // 切账号后清掉上一账号的快照和历史视图，避免短暂混显。
            UserDefaults.standard.removeObject(forKey: Self.lastHistoryAccountKeyDefaultsKey)
            snapshot = nil
            lastReliableSnapshot = nil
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
            didAutoSwitchToCredits = false
            loadedHistoryRange = nil
            loadedHistoryAccountKey = nil
            historyLoadGeneration += 1
            refresh()
        }
    }

    /// 切换浮层趋势图的时间范围（24 小时 / 7 天）并立即重新加载。
    func setCompactTrendDays(_ days: Int) {
        guard days == 1 || days == 7, compactTrendDays != days else { return }
        compactTrendDays = days
        reloadRecentHistory()
    }

    /// 用户选择的“显示哪个窗口”偏好。
    var windowPreference: WindowPreference {
        didSet {
            guard oldValue != windowPreference else { return }
            UserDefaults.standard.set(windowPreference.rawValue, forKey: Self.windowPreferenceDefaultsKey)
            if selectedMetricID != Self.creditsMetricID {
                selectedMetricID = nil
                persistMetricSelection()
            }
            reloadRecentHistory()
        }
    }

    /// 是否隐藏账号邮箱等身份信息（录屏分享时用）。
    /// true 时界面用掩码替代邮箱，套餐、登录方式与额度数据照常显示。
    var hideAccountEmail: Bool {
        didSet {
            guard oldValue != hideAccountEmail else { return }
            UserDefaults.standard.set(hideAccountEmail, forKey: Self.hideAccountEmailDefaultsKey)
        }
    }

    /// 可选规则：当前选中的百分比窗口明确为 0 且 Credits 可用时，切换菜单栏指标。
    var autoSwitchToCreditsWhenWindowEmpty: Bool {
        didSet {
            guard oldValue != autoSwitchToCreditsWhenWindowEmpty else { return }
            UserDefaults.standard.set(
                autoSwitchToCreditsWhenWindowEmpty,
                forKey: Self.autoSwitchToCreditsDefaultsKey
            )
        }
    }

    init() {
        let stored = UserDefaults.standard.integer(forKey: Self.refreshIntervalDefaultsKey)
        refreshInterval = RefreshInterval(rawValue: stored) ?? .default
        installations = QuotaProvider.availableInstallations()
        let storedInstallationID = UserDefaults.standard.string(
            forKey: Self.selectedInstallationDefaultsKey
        ) ?? ""
        // 持久化的选中安装可能已被卸载/移动：启动时校验，失效就回退自动模式，
        // 避免后续刷新一直报“未检测到 Codex”而界面看起来像没选过。
        if !storedInstallationID.isEmpty,
           !FileManager.default.isExecutableFile(atPath: storedInstallationID) {
            UserDefaults.standard.removeObject(forKey: Self.selectedInstallationDefaultsKey)
            selectedInstallationID = ""
        } else {
            selectedInstallationID = storedInstallationID
        }
        let pref = UserDefaults.standard.string(forKey: Self.windowPreferenceDefaultsKey)
        windowPreference = pref.flatMap(WindowPreference.init(rawValue:)) ?? .auto
        hideAccountEmail = UserDefaults.standard.bool(forKey: Self.hideAccountEmailDefaultsKey)
        autoSwitchToCreditsWhenWindowEmpty = UserDefaults.standard.bool(
            forKey: Self.autoSwitchToCreditsDefaultsKey
        )
        selectedMetricID = nil
    }

    /// 实际用于界面展示的快照：
    /// 优先用本轮刚刚拿到的 `snapshot`；如果当前拿不到或拿到的是本地回退（不可信），
    /// 就继续显示最近一次由 app-server 返回的 `lastReliableSnapshot`。
    /// 仅当两者都为空（首次启动还没拿到任何数据）时才为 nil。
    var displaySnapshot: QuotaSnapshot? {
        if let snapshot, snapshot.source == .appServer { return snapshot }
        return lastReliableSnapshot
    }

    /// 当前应展示的窗口（按 `windowPreference` 从 `displaySnapshot.windows` 里挑一个）。
    /// nil 表示"完全没有数据"。
    var displayWindow: RateWindow? {
        guard let snapshot = displaySnapshot else { return nil }
        if let selectedMetricID,
           selectedMetricID != Self.creditsMetricID,
           let selected = snapshot.windows.first(where: { $0.streamID == selectedMetricID }) {
            return selected
        }
        return Self.selectWindow(from: snapshot.windows, preference: windowPreference)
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
        guard id == Self.creditsMetricID
                || displaySnapshot?.windows.contains(where: { $0.streamID == id }) == true
        else { return }
        // 用户手动选择后，自动切换规则不再接管。
        didAutoSwitchToCredits = false
        selectedMetricID = id
        persistMetricSelection()
        reloadRecentHistory()
    }

    nonisolated static func shortMetricName(for window: RateWindow) -> String {
        switch window.kind {
        case .weekly: return "周"
        case .monthly: return "月"
        case .short:
            let hours = window.windowMinutes / 60
            if abs(hours - hours.rounded()) < 0.001 { return "\(Int(hours.rounded()))h" }
            return window.kind.displayName(windowMinutes: window.windowMinutes)
        case .other:
            return window.kind.displayName(windowMinutes: window.windowMinutes)
        }
    }

    /// 用户选了某个偏好，但当前账号没返回对应 kind 的窗口时为 true；UI 用于追加提示。
    var windowPreferenceIsFallback: Bool {
        guard let snapshot = displaySnapshot else { return false }
        switch windowPreference {
        case .auto:
            return false
        case .weekly:
            return !snapshot.windows.contains(where: { $0.kind == .weekly })
        case .monthly:
            return !snapshot.windows.contains(where: { $0.kind == .monthly })
        }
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

    /// 按用户偏好从一组窗口里选一个。
    /// - auto：周 → 月 → 其他长窗口 → 短窗口，保持应用原有“周额度”语义。
    /// - weekly / monthly：限定 kind；找不到就按 auto 顺序回退。
    /// 标记 nonisolated 是为了让测试（不在 MainActor 上）也能同步调用。
    nonisolated static func selectWindow(from windows: [RateWindow], preference: WindowPreference) -> RateWindow? {
        guard !windows.isEmpty else { return nil }
        switch preference {
        case .weekly:
            if let weekly = windows.first(where: { $0.kind == .weekly }) { return weekly }
        case .monthly:
            if let monthly = windows.first(where: { $0.kind == .monthly }) { return monthly }
        case .auto:
            break
        }
        for kind in [RateWindowKind.weekly, .monthly, .other, .short] {
            if let window = windows.first(where: { $0.kind == kind }) { return window }
        }
        return windows.first
    }

    func refresh() {
        guard !isRefreshing else {
            // 用户刚切换账号或主动打开面板时，不应因为上一轮尚未结束而丢掉刷新。
            refreshRequestedWhileBusy = true
            return
        }
        isRefreshing = true
        // activity 只在请求进行期间持有（最长约 8 秒超时），避免全天抑制 App Nap
        // 带来的持续能耗；定时器本身用 DispatchSource，休眠由睡眠通知处理。
        beginAutomaticRefreshActivity()
        Task {
            // 请求在途时用户可能切换账号：记录发起时的选择，结果写回前校验，
            // 避免旧账号快照短暂覆盖新账号界面（busy 补发的新轮次会接管）。
            let requestedInstallation = selectedInstallationID
            let accountMatches: () -> Bool = {
                self.selectedInstallationID == requestedInstallation
            }
            do {
                let value = try await provider.fetch(preferredExecutable: requestedInstallation.isEmpty ? nil : requestedInstallation)
                guard accountMatches() else { return }
                snapshot = value
                mergeInstallation(from: value)
                restoreMetricSelectionIfNeeded(for: value)
                revertAutomaticMetricSwitchIfRecovered(for: value)
                applyAutomaticMetricRuleIfNeeded(for: value)
                // 只有 app-server 实时数据才记为“可信”，用于失败时回退显示。
                // sessionLog 路径不污染 lastReliableSnapshot。
                if value.source == .appServer {
                    lastReliableSnapshot = value
                    recordHistory(value)
                }
                // app-server 成功时 isStale==false，此处 errorMessage 一定为 nil。
                // sessionLog 已不再走这条路径，保留判断仅作防御。
                errorMessage = value.isStale ? "本地记录已陈旧" : nil
            } catch {
                guard accountMatches() else { return }
                errorMessage = error.localizedDescription
            }
            isRefreshing = false
            endAutomaticRefreshActivity()
            if refreshRequestedWhileBusy {
                refreshRequestedWhileBusy = false
                refresh()
            }
        }
    }

    var currentHistoryAccountKey: String? {
        if let installation = displaySnapshot?.installation {
            return HistoryAccountKey.make(for: installation)
        }
        // 即使本次启动暂时离线，也允许查看上次成功账号已经落盘的历史。
        return UserDefaults.standard.string(forKey: Self.lastHistoryAccountKeyDefaultsKey)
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
            UserDefaults.standard.set(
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
        guard metricSelectionAccountKey != accountKey else { return }
        metricSelectionAccountKey = accountKey
        var selections = UserDefaults.standard.dictionary(
            forKey: Self.metricSelectionsDefaultsKey
        ) as? [String: String] ?? [:]
        let stored = selections[accountKey]
        // 持久化的 streamID 可能因服务端桶结构变化而失效：恢复时校验，
        // 无效就清除，避免菜单栏指标按钮全部不高亮、选择永远匹配不上。
        let isValid: Bool
        switch stored {
        case nil:
            isValid = true
        case Self.creditsMetricID:
            isValid = true
        case let id?:
            isValid = value.windows.contains { $0.streamID == id }
        }
        if isValid {
            selectedMetricID = stored
        } else {
            selections.removeValue(forKey: accountKey)
            UserDefaults.standard.set(selections, forKey: Self.metricSelectionsDefaultsKey)
            selectedMetricID = nil
        }
    }

    /// 自动切到 Credits 只是临时措施：窗口额度恢复（>0）后自动切回，
    /// 不把自动选择写进持久化配置。
    private func revertAutomaticMetricSwitchIfRecovered(for value: QuotaSnapshot) {
        guard didAutoSwitchToCredits,
              selectedMetricID == Self.creditsMetricID else { return }
        let preferredWindow = Self.selectWindow(from: value.windows, preference: windowPreference)
        if (preferredWindow?.remainingPercent ?? 0) > 0 {
            didAutoSwitchToCredits = false
            selectedMetricID = nil
        }
    }

    private func applyAutomaticMetricRuleIfNeeded(for value: QuotaSnapshot) {
        guard autoSwitchToCreditsWhenWindowEmpty,
              !isDisplayingCredits,
              !didAutoSwitchToCredits,
              Self.selectWindow(from: value.windows, preference: windowPreference)?.remainingPercent == 0,
              value.credits?.isAvailable == true
        else { return }
        didAutoSwitchToCredits = true
        selectedMetricID = Self.creditsMetricID
        // 故意不持久化：这是一次性自动切换，窗口恢复或用户手动选择后即失效。
    }

    private func persistMetricSelection() {
        guard let accountKey = metricSelectionAccountKey ?? currentHistoryAccountKey else { return }
        var selections = UserDefaults.standard.dictionary(
            forKey: Self.metricSelectionsDefaultsKey
        ) as? [String: String] ?? [:]
        if let selectedMetricID {
            selections[accountKey] = selectedMetricID
        } else {
            selections.removeValue(forKey: accountKey)
        }
        UserDefaults.standard.set(selections, forKey: Self.metricSelectionsDefaultsKey)
    }

    func startAutomaticRefresh() {
        registerSleepWakeObservers()
        guard !isAsleep, automaticRefreshTimer == nil else { return }

        // 先在后台把历史库打开（迁移可能耗时），再启动首轮刷新，避免主线程卡顿。
        Task {
            await bootstrapHistoryStoreIfNeeded()
            refresh()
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
        } else {
            // 打开失败（磁盘/权限/数据库损坏）必须可见，不能让历史功能静默不可用。
            historyErrorMessage = "历史数据库不可用"
        }
    }

    /// 面板打开：立即刷新拿最新数据，提升打开瞬间的新鲜度。
    func panelDidAppear() {
        guard !isAsleep else { return }
        refresh()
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

    /// 一键发起重新认证：ChatGPT 桌面版直接打开应用授权；
    /// CLI 版本打开终端并自动运行 codex login（OAuth 需要浏览器交互，终端环境最完整）。
    func startReauthentication() {
        guard let installation = displaySnapshot?.installation else { return }
        if installation.path.contains("ChatGPT.app") {
            // path 形如 …/ChatGPT.app/Contents/Resources/codex，上溯三级到 .app。
            let appURL = URL(fileURLWithPath: installation.path)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            NSWorkspace.shared.open(appURL)
        } else {
            let script = """
            tell application "Terminal"
              activate
              do script "\\\"\(installation.path)\\\" login"
            end tell
            """
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", script]
            try? task.run()
        }
    }

    /// 设置页诊断：显式读取本地会话日志里的最近一次额度快照。
    /// 只读、不进入定时刷新、不写入历史数据库。
    func loadLocalSessionDiagnostic() async -> String {
        do {
            let snapshot = try await Task.detached {
                try QuotaProvider().fetchFromLocalFallback()
            }.value
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "M月d日 HH:mm:ss"
            var lines = ["本地快照时间：\(formatter.string(from: snapshot.observedAt))"]
            for window in snapshot.windows {
                lines.append("\(window.displayName)：剩余 \(QuotaSnapshot.format(percent: window.remainingPercent))%")
            }
            if let credits = snapshot.credits {
                lines.append("Credits：\(credits.displayText)")
            }
            lines.append("注意：这是会话日志中的旧快照，不代表当前额度，也不会写入历史。")
            return lines.joined(separator: "\n")
        } catch {
            return "未能从本地会话读取快照：\(error.localizedDescription)"
        }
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
        scheduleAutomaticRefresh()
    }
}
