import Foundation
import Testing
@testable import CodexQuota

private actor DelayedQuotaProvider: QuotaProviding {
    private var requestedPaths: [String?] = []

    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot {
        requestedPaths.append(preferredExecutable)
        if preferredExecutable == "/bin/echo" {
            try await Task.sleep(nanoseconds: 120_000_000)
        } else {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let installation = CodexInstallation(
            path: preferredExecutable ?? "/automatic/codex",
            displayName: "Test Codex",
            accountEmail: "person@example.com",
            planType: "pro",
            accountType: "chatgpt"
        )
        return QuotaSnapshot(
            windows: [RateWindow(
                usedPercent: preferredExecutable == "/bin/echo" ? 10 : 20,
                windowMinutes: 10_080,
                resetsAt: Date().addingTimeInterval(3_600),
                kind: .weekly,
                limitID: "codex",
                label: nil,
                role: .primary
            )],
            additionalBucketCount: 1,
            resetCredits: nil,
            credits: nil,
            observedAt: Date(),
            source: .appServer,
            installation: installation
        )
    }

    func inspectInstallations() async -> [CodexInstallation] { [] }

    func requests() -> [String?] { requestedPaths }
}

/// 带 ChatGPT 账号 ID 的额度 provider：只有带账号 ID 时 AppModel 才会拉套餐有效期。
private actor IdentifiedQuotaProvider: QuotaProviding {
    let accountID: String

    init(accountID: String) { self.accountID = accountID }

    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot {
        let installation = CodexInstallation(
            path: "/automatic/codex",
            displayName: "Test Codex",
            accountEmail: "person@example.com",
            planType: "pro",
            accountType: "chatgpt",
            chatgptAccountID: accountID
        )
        return QuotaSnapshot(
            windows: [RateWindow(
                usedPercent: 20,
                windowMinutes: 10_080,
                resetsAt: Date().addingTimeInterval(3_600),
                kind: .weekly,
                limitID: "codex",
                label: nil,
                role: .primary
            )],
            additionalBucketCount: 0,
            resetCredits: nil,
            credits: nil,
            observedAt: Date(),
            source: .appServer,
            installation: installation
        )
    }

    func inspectInstallations() async -> [CodexInstallation] { [] }
}

/// 记录套餐接口调用次数，并可返回不断变化的 active_until（模拟换套餐/续费）。
private actor CountingPlanSubscriptionProvider: PlanSubscriptionProviding {
    private(set) var fetchCount = 0
    private let baseDate: Date

    init(baseDate: Date) { self.baseDate = baseDate }

    func fetch(accountID: String) async throws -> PlanSubscription? {
        fetchCount += 1
        // 每次调用返回不同的有效期，便于断言界面是否拿到了最新值。
        return PlanSubscription(
            accountID: accountID,
            activeUntil: baseDate.addingTimeInterval(TimeInterval(fetchCount) * 86_400),
            fractionalSecondDigits: 0,
            observedAt: Date()
        )
    }
}

private func isolatedDefaults() -> (defaults: UserDefaults, suite: String) {
    let suite = "CodexQuotaTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

@MainActor
@Test func switchingAccountDuringRefreshReleasesBusyStateAndFetchesNewAccount() async throws {
    let provider = DelayedQuotaProvider()
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    isolated.defaults.set("/bin/echo", forKey: "selectedCodexExecutable")
    let model = AppModel(provider: provider, defaults: isolated.defaults)

    model.refresh()
    while await provider.requests().isEmpty {
        await Task.yield()
    }

    // 第一轮仍在读取 A 时切到 B；旧实现会从 guard 直接 return，永久卡在 isRefreshing。
    model.selectedInstallationID = "/bin/ls"

    let deadline = Date().addingTimeInterval(2)
    while model.isRefreshing && Date() < deadline {
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(!model.isRefreshing)
    #expect(model.snapshot?.installation?.path == "/bin/ls")
    #expect(await provider.requests() == ["/bin/echo", "/bin/ls"])
}

@MainActor
@Test func missingCreditsFallsBackToAvailableQuotaWindow() async throws {
    let provider = DelayedQuotaProvider()
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let defaults = isolated.defaults
    let installation = CodexInstallation(
        path: "/bin/ls",
        displayName: "Test Codex",
        accountEmail: "person@example.com",
        planType: "pro",
        accountType: "chatgpt"
    )
    defaults.set("/bin/ls", forKey: "selectedCodexExecutable")
    defaults.set(
        [HistoryAccountKey.make(for: installation): AppModel.creditsMetricID],
        forKey: "menuBarMetricSelectionsByAccount"
    )
    let model = AppModel(provider: provider, defaults: defaults)

    model.refresh()
    let deadline = Date().addingTimeInterval(2)
    while model.isRefreshing && Date() < deadline {
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(model.selectedMetricID == nil)
    #expect(model.menuBarMetricText == "80%")
}

@MainActor
@Test func switchingAccountClearsPreviouslyDisplayedSnapshotImmediately() async throws {
    let provider = DelayedQuotaProvider()
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    isolated.defaults.set("/bin/ls", forKey: "selectedCodexExecutable")
    let model = AppModel(provider: provider, defaults: isolated.defaults)

    model.refresh()
    let deadline = Date().addingTimeInterval(2)
    while model.isRefreshing && Date() < deadline {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(model.displaySnapshot?.installation?.path == "/bin/ls")

    model.selectedInstallationID = "/bin/echo"
    #expect(model.displaySnapshot == nil)
}

/// 等待闭包条件成立（轮询），超时则抛出。
private func waitUntil(
    timeout: TimeInterval = 2,
    condition: @Sendable () async -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    struct WaitTimeout: Error {}
    if await !condition() { throw WaitTimeout() }
}

@MainActor
@Test func automaticRefreshKeepsPlanSubscriptionThrottled() async throws {
    let quota = IdentifiedQuotaProvider(accountID: "account-123")
    let base = Date(timeIntervalSince1970: 2_000_000_000)
    let plan = CountingPlanSubscriptionProvider(baseDate: base)
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let model = AppModel(
        provider: quota,
        defaults: isolated.defaults,
        planSubscriptionProvider: plan
    )

    // 首轮自动刷新会拉一次套餐。
    model.refresh()
    try await waitUntil { await plan.fetchCount == 1 }

    // 1 小时节流窗口内的后续自动刷新不得再请求套餐接口。
    model.refresh()
    model.refresh()
    try await Task.sleep(nanoseconds: 150_000_000)
    #expect(await plan.fetchCount == 1)
}

@MainActor
@Test func manualRefreshBypassesPlanSubscriptionThrottle() async throws {
    let quota = IdentifiedQuotaProvider(accountID: "account-123")
    let base = Date(timeIntervalSince1970: 2_000_000_000)
    let plan = CountingPlanSubscriptionProvider(baseDate: base)
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let model = AppModel(
        provider: quota,
        defaults: isolated.defaults,
        planSubscriptionProvider: plan
    )

    // 首轮刷新拿到第 1 次套餐结果（有效期 = base + 1 天）。
    model.refresh()
    try await waitUntil { await plan.fetchCount == 1 }
    let firstActiveUntil = try #require(model.planSubscription?.activeUntil)
    #expect(firstActiveUntil == base.addingTimeInterval(86_400))

    // 节流窗口内的普通自动刷新不会更新；手动强制刷新应立即再拉一次并覆盖为最新值。
    model.refresh()
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(await plan.fetchCount == 1)

    model.refresh(forcePlanSubscription: true)
    try await waitUntil { await plan.fetchCount == 2 }
    #expect(model.planSubscription?.activeUntil == base.addingTimeInterval(2 * 86_400))

    // 强制刷新后节流窗口重新计时：随后的自动刷新仍受节流保护。
    model.refresh()
    try await Task.sleep(nanoseconds: 150_000_000)
    #expect(await plan.fetchCount == 2)
}
