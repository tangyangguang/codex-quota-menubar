import Foundation
import Testing
@testable import CodexQuota

@Test func panelCreditsDistinguishesMissingZeroUnlimitedAndUnknownBalance() {
    #expect(QuotaPanelPresentation.creditsText(nil) == "未返回 Credits 信息")
    #expect(QuotaPanelPresentation.creditsText(CreditsInfo(hasCredits: false, unlimited: false, balance: "0")) == "0 Credits")
    #expect(QuotaPanelPresentation.creditsText(CreditsInfo(hasCredits: true, unlimited: true, balance: nil)) == "Unlimited")
    #expect(QuotaPanelPresentation.creditsText(CreditsInfo(hasCredits: true, unlimited: false, balance: nil)) == "可用 · 未返回数值")
    #expect(QuotaPanelPresentation.creditsText(CreditsInfo(hasCredits: false, unlimited: false, balance: nil)) == "不可用 · 未返回数值")
    #expect(QuotaPanelPresentation.creditsText(CreditsInfo(hasCredits: true, unlimited: false, balance: "120.50")) == "120.5 Credits")
    #expect(QuotaPanelPresentation.creditsText(CreditsInfo(hasCredits: true, unlimited: false, balance: "invalid")) == "可用 · 未返回数值")
}

@Test func panelResetTextDoesNotClaimAnOverdueWindowHasReset() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(QuotaPanelPresentation.resetText(until: now, now: now) == "已到计划重置时间 · 等待更新")
    #expect(QuotaPanelPresentation.resetText(until: now.addingTimeInterval(-60), now: now) == "已到计划重置时间 · 等待更新")
    #expect(QuotaPanelPresentation.resetText(until: now.addingTimeInterval(30), now: now) == "不到 1 分钟后重置")
    #expect(QuotaPanelPresentation.resetText(until: now.addingTimeInterval(4_800), now: now) == "1 小时 20 分后重置")
    #expect(QuotaPanelPresentation.resetText(until: now.addingTimeInterval(187_200), now: now) == "2 天 4 小时后重置")
}

@Test func panelPlanExpirationPreservesServerPrecisionAndCountdownBoundary() {
    let date = Date(timeIntervalSince1970: 1_800_000_000.125)
    let subscription = PlanSubscription(
        accountID: "account-123",
        activeUntil: date,
        fractionalSecondDigits: 3,
        observedAt: Date(timeIntervalSince1970: 1)
    )
    let utc = TimeZone(secondsFromGMT: 0)!
    #expect(QuotaPanelPresentation.planActiveUntilText(subscription, timeZone: utc) == "2027-01-15 08:00:00.125")
    #expect(QuotaPanelPresentation.planCountdownText(until: date, now: date) == "已到本期有效截止时间")
    #expect(QuotaPanelPresentation.planCountdownText(until: date, now: date.addingTimeInterval(-3_661)) == "还剩 01:01:01")
    #expect(QuotaPanelPresentation.planCountdownText(until: date, now: date.addingTimeInterval(-90_061)) == "还剩 1 天 01:01:01")
}

@Test func panelResetCreditListQualifiesMissingAndPartialDetails() {
    let expiry = Date(timeIntervalSince1970: 1_800_000_000)
    func detail(_ id: String, _ date: Date?) -> ResetCreditDetail {
        ResetCreditDetail(id: id, resetType: "test", status: "available", title: nil,
                          description: nil, grantedAt: expiry.addingTimeInterval(-86_400), expiresAt: date)
    }
    #expect(QuotaPanelPresentation.resetCreditCoverageText(ResetCreditInfo(availableCount: 0, credits: [])) == nil)
    #expect(QuotaPanelPresentation.resetCreditCoverageText(ResetCreditInfo(availableCount: 2, credits: [])) == "服务未返回券详情")
    #expect(QuotaPanelPresentation.resetCreditCoverageText(ResetCreditInfo(availableCount: 2, credits: [detail("one", expiry)])) == "仅返回 1 张券详情，可用总数以服务端为准。")
    #expect(QuotaPanelPresentation.resetCreditCoverageText(ResetCreditInfo(availableCount: 2, credits: [detail("one", expiry), detail("two", nil)])) == nil)
    #expect(QuotaPanelPresentation.resetCreditCoverageText(ResetCreditInfo(availableCount: 1, credits: [detail("one", expiry)])) == nil)
}

private struct PanelFixtureProvider: QuotaProviding {
    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot {
        QuotaSnapshot(
            windows: [RateWindow(usedPercent: 31.5, windowMinutes: 10_080,
                                 resetsAt: Date().addingTimeInterval(3_600), kind: .weekly,
                                 limitID: "test", label: nil, role: .primary)],
            additionalBucketCount: 1, resetCredits: ResetCreditInfo(availableCount: 0, credits: []),
            credits: CreditsInfo(hasCredits: true, unlimited: false, balance: "120.5"),
            observedAt: Date(), source: .appServer,
            installation: CodexInstallation(path: "/fixture/codex", displayName: "Fixture",
                                            accountEmail: "person@example.com", planType: "pro", accountType: "chatgpt")
        )
    }
    func inspectInstallations() async -> [CodexInstallation] { [] }
}

@MainActor
@Test func panelMetricSelectionPreservesBothTrendRangesAndCreditsSwitching() async throws {
    let suite = "CodexQuotaTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(provider: PanelFixtureProvider(), defaults: defaults)
    model.refresh()
    let deadline = Date().addingTimeInterval(2)
    while model.isRefreshing && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    let window = try #require(model.displayWindow)
    #expect(model.menuBarMetricText == "68.5%")
    model.setCompactTrendDays(1)
    model.selectMetric(id: AppModel.creditsMetricID)
    #expect(model.isDisplayingCredits)
    #expect(model.menuBarMetricText == "120.5")
    #expect(model.compactTrendDays == 1)
    model.setCompactTrendDays(7)
    #expect(model.isDisplayingCredits)
    model.selectMetric(id: window.streamID)
    #expect(!model.isDisplayingCredits)
    #expect(model.menuBarMetricText == "68.5%")
    #expect(model.compactTrendDays == 7)
}
