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
/// - auto：按当前账号可用的最长周/月窗口选，找不到再退到任何非 short 窗口的最长。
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
    private let provider = QuotaProvider()
    @ObservationIgnored private var automaticRefreshTimer: DispatchSourceTimer?
    @ObservationIgnored private var automaticRefreshActivity: NSObjectProtocol?
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var refreshRequestedWhileBusy = false
    @ObservationIgnored private var didRegisterSleepWakeObservers = false

    private static let refreshIntervalDefaultsKey = "refreshIntervalSeconds"
    private static let selectedInstallationDefaultsKey = "selectedCodexExecutable"
    private static let windowPreferenceDefaultsKey = "windowPreference"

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
            // 切账号后，旧的 lastReliableSnapshot 不再适用，先清掉，
            // 本轮 refresh 拿到新账号的实时值后再回填。
            lastReliableSnapshot = nil
            refresh()
        }
    }

    /// 用户选择的"显示哪个窗口"偏好。
    var windowPreference: WindowPreference {
        didSet {
            guard oldValue != windowPreference else { return }
            UserDefaults.standard.set(windowPreference.rawValue, forKey: Self.windowPreferenceDefaultsKey)
        }
    }

    init() {
        let stored = UserDefaults.standard.integer(forKey: Self.refreshIntervalDefaultsKey)
        refreshInterval = RefreshInterval(rawValue: stored) ?? .default
        installations = QuotaProvider.availableInstallations()
        selectedInstallationID = UserDefaults.standard.string(
            forKey: Self.selectedInstallationDefaultsKey
        ) ?? ""
        let pref = UserDefaults.standard.string(forKey: Self.windowPreferenceDefaultsKey)
        windowPreference = pref.flatMap(WindowPreference.init(rawValue:)) ?? .auto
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
        return Self.selectWindow(from: snapshot.windows, preference: windowPreference)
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

    /// 实际"已生效"的窗口选择（处理回退后），用于副标题等显示。
    var effectiveWindowKind: RateWindowKind? { displayWindow?.kind }

    /// 是否在用陈旧数据展示（当前轮次刷新失败/未取到，只能显示上次成功的值）。
    var isShowingStaleData: Bool {
        displaySnapshot != nil && snapshot?.source != .appServer
    }

    var menuBarText: String {
        guard let window = displayWindow else { return "未%" }
        return "\(QuotaSnapshot.format(percent: window.remainingPercent))%"
    }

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

    /// 当前账号的"副窗口"：跟 `displayWindow` 不在一个 kind、且不是 short 的最长一个。
    /// 用于"选了月也展示 5h 窗口"这种集中显示。
    /// 自动模式下会优先展示 short（如 5h），因为主窗口已经是周/月。
    var secondaryWindow: RateWindow? {
        guard let display = displayWindow, let snapshot = displaySnapshot else { return nil }
        let candidates = snapshot.windows.filter { $0.windowMinutes != display.windowMinutes }
        switch display.kind {
        case .short, .weekly, .monthly:
            // 主窗口是长周期，找一个 short（5h）做副窗口
            if let short = candidates.first(where: { $0.kind == .short }) { return short }
        case .other:
            break
        }
        return candidates.first
    }

    /// 按用户偏好从一组窗口里选一个。
    /// windows 已按 windowMinutes 降序排好（长 → 短），所以取"第一个匹配项"就是"最长的匹配项"。
    /// - auto：在 weekly/monthly/other 里取最长的（跳过 short）。
    /// - weekly / monthly：限定 kind；找不到就回退到"非 short 的最长"，再不行就任意第一个。
    /// 标记 nonisolated 是为了让测试（不在 MainActor 上）也能同步调用。
    nonisolated static func selectWindow(from windows: [RateWindow], preference: WindowPreference) -> RateWindow? {
        guard !windows.isEmpty else { return nil }
        let acceptable: Set<RateWindowKind>
        switch preference {
        case .auto:
            acceptable = [.weekly, .monthly, .other]
        case .weekly:
            acceptable = [.weekly]
        case .monthly:
            acceptable = [.monthly]
        }
        if let first = windows.first(where: { acceptable.contains($0.kind) }) {
            return first
        }
        // 偏好不可用：回退到非 short 窗口里最长的，再不行就任意。
        if let first = windows.first(where: { $0.kind != .short }) {
            return first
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
        Task {
            do {
                let preferred = selectedInstallationID.isEmpty ? nil : selectedInstallationID
                let value = try await provider.fetch(preferredExecutable: preferred)
                snapshot = value
                mergeInstallation(from: value)
                // 只有 app-server 实时数据才记为"可信"，用于失败时回退显示。
                // sessionLog 路径不污染 lastReliableSnapshot。
                if value.source == .appServer {
                    lastReliableSnapshot = value
                }
                // app-server 成功时 isStale==false，此处 errorMessage 一定为 nil。
                // sessionLog 已不再走这条路径，保留判断仅作防御。
                errorMessage = value.isStale ? "本地记录已陈旧" : nil
            } catch {
                errorMessage = error.localizedDescription
            }
            isRefreshing = false
            if refreshRequestedWhileBusy {
                refreshRequestedWhileBusy = false
                refresh()
            }
        }
    }

    func startAutomaticRefresh() {
        registerSleepWakeObservers()
        guard !isAsleep, automaticRefreshTimer == nil else { return }

        refresh()
        scheduleAutomaticRefresh()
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
        beginAutomaticRefreshActivity()

        // MenuBarExtra 面板关闭后，普通 RunLoop Timer 可能被 App Nap 大幅延后。
        // DispatchSourceTimer 配合显式 activity，保证用户设定的 30 秒后台刷新语义。
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + .seconds(refreshInterval.rawValue),
            repeating: .seconds(refreshInterval.rawValue),
            leeway: .seconds(1)
        )
        timer.setEventHandler { [weak self] in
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
        endAutomaticRefreshActivity()
    }

    private func resumeAutomaticRefresh() {
        isAsleep = false
        guard automaticRefreshTimer == nil else { return }
        refresh()
        scheduleAutomaticRefresh()
    }
}
