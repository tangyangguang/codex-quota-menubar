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
