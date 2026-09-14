import Foundation
import Testing
@testable import CodexQuota

// MARK: - 合成 fixture（形状对齐 AIHOT /api/v1/codex-resets schema v1，非真实账号数据）

private func makeFixtureJSON() -> String {
    """
    {
      "schemaVersion": 1,
      "timezone": "Asia/Shanghai",
      "checkedAt": "2026-09-12T16:10:00.000+08:00",
      "historyFrom": "2026-06-12T00:00:00.000+08:00",
      "count": 6,
      "events": [
        {
          "id": "upcoming-reset",
          "type": "direct_reset",
          "label": "全员重置",
          "status": "announced",
          "title": "Tibo 预告将重置额度",
          "scope": "所有付费订阅",
          "createdAt": "2026-09-12T10:00:00.000+08:00",
          "updatedAt": "2026-09-12T10:00:00.000+08:00",
          "confirmedAt": null,
          "occurredOn": null,
          "confirmationBasis": null,
          "schedule": {
            "precision": "window",
            "from": "2026-09-13T09:00:00.000+08:00",
            "through": "2026-09-13T10:00:00.000+08:00",
            "label": "北京时间预计 9月13日 09:00–10:00"
          },
          "posts": [
            {
              "id": "p1",
              "publishedAt": "2026-09-12T10:00:00.000+08:00",
              "stage": "预告",
              "text": "我们将重置所有付费用户的 Codex 用量限额。",
              "originalText": "We are resetting usage limits.",
              "url": "https://x.com/thsottiaux/status/1"
            }
          ],
          "url": "https://aihot.news/codex-reset"
        },
        {
          "id": "deadline-credit",
          "type": "reset_credit",
          "label": "发重置卡",
          "status": "announced",
          "title": "预告发放重置卡",
          "scope": "",
          "createdAt": "2026-09-12T11:00:00.000+08:00",
          "updatedAt": "2026-09-12T11:00:00.000+08:00",
          "confirmedAt": null,
          "occurredOn": null,
          "confirmationBasis": null,
          "schedule": {
            "precision": "deadline",
            "from": "2026-09-12T18:00:00.000+08:00",
            "through": "2026-09-12T18:00:00.000+08:00",
            "label": "北京时间预计 9月12日 18:00 前"
          },
          "posts": [],
          "url": "https://aihot.news/codex-reset"
        },
        {
          "id": "confirmed-reset",
          "type": "direct_reset",
          "label": "全员重置",
          "status": "confirmed",
          "title": "Codex 额度重置已完成",
          "scope": "",
          "createdAt": "2026-09-11T09:00:00.000+08:00",
          "updatedAt": "2026-09-11T10:00:00.000+08:00",
          "confirmedAt": "2026-09-11T10:00:00.000+08:00",
          "occurredOn": null,
          "confirmationBasis": "source_post",
          "schedule": null,
          "posts": [
            {
              "id": "p2",
              "publishedAt": "2026-09-11T10:00:00.000+08:00",
              "stage": "确认完成",
              "text": "重置已完成。",
              "originalText": "Reset is done.",
              "url": "https://x.com/thsottiaux/status/2"
            }
          ],
          "url": "https://aihot.news/codex-reset"
        },
        {
          "id": "confirmed-credit",
          "type": "reset_credit",
          "label": "发重置卡",
          "status": "confirmed",
          "title": "重置卡已发放",
          "scope": "Plus、Pro、Business",
          "createdAt": "2026-09-05T04:57:17.000+08:00",
          "updatedAt": "2026-09-05T12:00:00.000+08:00",
          "confirmedAt": "2026-09-08T12:05:53.000+08:00",
          "occurredOn": "2026-09-05",
          "confirmationBasis": "receipt_review",
          "schedule": {
            "precision": "deadline",
            "from": "2026-09-05T15:00:00.000+08:00",
            "through": "2026-09-05T15:00:00.000+08:00",
            "label": "北京时间预计 9月5日 15:00 前"
          },
          "posts": [],
          "url": "https://aihot.news/codex-reset"
        },
        {
          "id": "old-reset",
          "type": "direct_reset",
          "label": "全员重置",
          "status": "confirmed",
          "title": "Codex 额度重置已完成",
          "scope": "",
          "createdAt": "2026-08-01T09:00:00.000+08:00",
          "updatedAt": "2026-08-01T10:00:00.000+08:00",
          "confirmedAt": "2026-08-01T10:00:00.000+08:00",
          "occurredOn": null,
          "confirmationBasis": "source_post",
          "schedule": null,
          "posts": [],
          "url": "https://aihot.news/codex-reset"
        },
        {
          "id": "unknown-kind",
          "type": "some_future_type",
          "label": "未知分类",
          "status": "draft",
          "title": "服务端未来可能新增的事件类型",
          "scope": "",
          "createdAt": "2026-09-10T09:00:00.000+08:00",
          "updatedAt": "2026-09-10T09:00:00.000+08:00",
          "confirmedAt": null,
          "occurredOn": null,
          "confirmationBasis": null,
          "schedule": {
            "precision": "someday",
            "from": "2026-09-10T09:00:00.000+08:00",
            "through": "2026-09-10T09:00:00.000+08:00",
            "label": "未知精度"
          },
          "posts": [],
          "url": "https://aihot.news/codex-reset"
        }
      ]
    }
    """
}

private func decodeFixture() throws -> ResetFeedResponse {
    let data = makeFixtureJSON().data(using: .utf8)!
    return try ResetFeedResponse.makeDecoder().decode(ResetFeedResponse.self, from: data)
}

// MARK: - 解码与字段

@Test func resetFeedFixtureDecodesWithLenientEnumsAndNullableFields() throws {
    let feed = try decodeFixture()
    #expect(feed.schemaVersion == 1)
    #expect(feed.timezone == "Asia/Shanghai")
    #expect(feed.events.count == 6)
    #expect(feed.count == 6)
    #expect(feed.checkedAt != nil)

    let byID = Dictionary(uniqueKeysWithValues: feed.events.map { ($0.id, $0) })
    // 已知枚举正确解析。
    #expect(byID["upcoming-reset"]?.type == .directReset)
    #expect(byID["deadline-credit"]?.type == .resetCredit)
    #expect(byID["confirmed-reset"]?.status == .confirmed)
    // 未知枚举必须落到 .other，而不是解码失败。
    #expect(byID["unknown-kind"]?.type == .other)
    #expect(byID["unknown-kind"]?.status == .other)
    #expect(byID["unknown-kind"]?.schedule?.precision == .other)
    // 可空字段与空 scope。
    #expect(byID["confirmed-reset"]?.schedule == nil)
    #expect(byID["deadline-credit"]?.scopeText == nil)
    #expect(byID["confirmed-credit"]?.scopeText == "Plus、Pro、Business")
    // URL 与帖子。
    #expect(byID["upcoming-reset"]?.latestPost?.url?.absoluteString
            == "https://x.com/thsottiaux/status/1")
}

// MARK: - 派生逻辑

@Test func upcomingEventsOnlyIncludesFutureAnnouncedSortedAscending() throws {
    let feed = try decodeFixture()
    // 现在 = 2026-09-12 12:00 +08:00：两条预告都在未来。
    let now = ISO8601DateParsing.parse("2026-09-12T12:00:00.000+08:00")!
    let upcoming = feed.upcomingEvents(now: now)
    #expect(upcoming.map(\.id) == ["deadline-credit", "upcoming-reset"])
    // 已确认事件永远不出现在预告里。
    #expect(upcoming.contains { $0.status == .confirmed } == false)

    // 到 9月12日 19:00：deadline-credit 已过，upcoming-reset 还在未来。
    let later = ISO8601DateParsing.parse("2026-09-12T19:00:00.000+08:00")!
    #expect(feed.upcomingEvents(now: later).map(\.id) == ["upcoming-reset"])

    // 9月13日 11:00：两条预告都过期，进入 overdue。
    let after = ISO8601DateParsing.parse("2026-09-13T11:00:00.000+08:00")!
    #expect(feed.upcomingEvents(now: after).isEmpty)
    #expect(Set(feed.overdueAnnouncedEvents(now: after).map(\.id))
            == ["deadline-credit", "upcoming-reset"])
    // 刚过期 1 小时：仍在 48 小时告警窗口内。
    #expect(Set(feed.overdueAnnouncedEvents(now: after, withinHours: 48).map(\.id))
            == ["deadline-credit", "upcoming-reset"])

    // 9月16日：9/12 18:00 过期的预告已超出 48 小时（约 89 小时），不再头部告警；
    // 9/13 10:00 过期的仍在 48 小时边缘内（约 73 小时，也超出）→ 两者都不告警。
    let daysLater = ISO8601DateParsing.parse("2026-09-16T11:00:00.000+08:00")!
    #expect(feed.overdueAnnouncedEvents(now: daysLater, withinHours: 48).isEmpty)
    // 不传窗口时仍能取到全部历史预告，供列表展示“待确认”标签。
    #expect(Set(feed.overdueAnnouncedEvents(now: daysLater).map(\.id))
            == ["deadline-credit", "upcoming-reset"])
}

@Test func confirmedEventsSortedByConfirmedAtDescending() throws {
    let feed = try decodeFixture()
    let now = ISO8601DateParsing.parse("2026-09-12T12:00:00.000+08:00")!
    let confirmed = feed.confirmedEvents(now: now)
    // confirmed-reset 确认于 9/11，晚于 confirmed-credit 的 9/8。
    #expect(confirmed.map(\.id) == ["confirmed-reset", "confirmed-credit", "old-reset"])
}

@Test func statsCountOnlyConfirmedWithinWindow() throws {
    let feed = try decodeFixture()
    let now = ISO8601DateParsing.parse("2026-09-12T12:00:00.000+08:00")!
    let stats30 = feed.stats(within: 30, now: now)
    #expect(stats30.directResets == 1)   // confirmed-reset（9/11），old-reset（8/1）超出窗口
    #expect(stats30.resetCredits == 1)   // confirmed-credit（9/8 确认）
    // 预告不计入统计。
    let statsAll = feed.stats(within: 3650, now: now)
    #expect(statsAll.directResets == 2)
    #expect(statsAll.resetCredits == 1)
}

@Test func recentEventsSortedDescendingAndRespectsLimit() throws {
    let feed = try decodeFixture()
    let now = ISO8601DateParsing.parse("2026-09-12T12:00:00.000+08:00")!
    let top3 = feed.recentEvents(limit: 3, now: now)
    #expect(top3.count == 3)
    // 9/13 09:00 的预告最晚、排最前，随后是 9/12 18:00 预告与 9/11 的确认。
    #expect(top3.map(\.id) == ["upcoming-reset", "deadline-credit", "confirmed-reset"])
}

// MARK: - 倒计时

@Test func countdownTextForEachPrecision() throws {
    let now = ISO8601DateParsing.parse("2026-09-12T12:00:00.000+08:00")!
    let feed = try decodeFixture()
    let byID = Dictionary(uniqueKeysWithValues: feed.events.map { ($0.id, $0) })

    // window：9/13 09:00 开始，距 9/12 12:00 为 21 小时。
    #expect(byID["upcoming-reset"]?.countdownText(now: now) == "约 21 小时后开始")
    // deadline：9/12 18:00 截止，余 6 小时。
    #expect(byID["deadline-credit"]?.countdownText(now: now) == "6 小时内截止")
    // 已确认事件没有 schedule 时不给倒计时。
    #expect(byID["confirmed-reset"]?.countdownText(now: now) == nil)

    // 时间窗进行中。
    let inside = ISO8601DateParsing.parse("2026-09-13T09:30:00.000+08:00")!
    #expect(byID["upcoming-reset"]?.countdownText(now: inside) == "预计时间窗口进行中")
    // 时间窗过后不允许再显示倒计时。
    let after = ISO8601DateParsing.parse("2026-09-13T11:00:00.000+08:00")!
    #expect(byID["upcoming-reset"]?.countdownText(now: after) == nil)
}

@Test func compactDurationFormatting() {
    #expect(ResetEvent.compactDuration(300) == "5 分钟")
    #expect(ResetEvent.compactDuration(59 * 60) == "59 分钟")
    #expect(ResetEvent.compactDuration(2 * 3_600) == "2 小时")
    #expect(ResetEvent.compactDuration(2 * 3_600 + 5 * 60) == "2 小时 5 分")
    #expect(ResetEvent.compactDuration(26 * 3_600) == "1 天 2 小时")
    // 不足 1 分钟也至少展示 1 分钟，不显示 0 分钟。
    #expect(ResetEvent.compactDuration(20) == "1 分钟")
}

@Test func upcomingHeadlineByType() throws {
    let feed = try decodeFixture()
    let byID = Dictionary(uniqueKeysWithValues: feed.events.map { ($0.id, $0) })
    #expect(byID["upcoming-reset"]?.upcomingHeadline == "下一次全员重置")
    #expect(byID["deadline-credit"]?.upcomingHeadline == "重置卡即将发放")
    #expect(byID["unknown-kind"]?.upcomingHeadline == "下一次重置相关动态")
}

// MARK: - AppModel 拉取行为

private actor StubResetFeedProvider: ResetFeedProviding {
    private var queued: [Result<ResetFeedFetchResult, Error>]
    private(set) var callCount = 0
    private(set) var receivedETags: [String?] = []

    init(_ results: [Result<ResetFeedFetchResult, Error>]) {
        self.queued = results
    }

    func fetch(etag: String?) async throws -> ResetFeedFetchResult {
        callCount += 1
        receivedETags.append(etag)
        if queued.count > 1 { return try queued.removeFirst().get() }
        return try queued[0].get()
    }
}

private struct StubFeedError: LocalizedError {
    var errorDescription: String? { "网络不通（测试桩）" }
}

private func makeFeedFixture() -> ResetFeedResponse {
    // 测试路径上保证解码成功；fixture 本身已被解码测试覆盖。
    try! decodeFixture()
}

private func isolatedDefaults() -> (defaults: UserDefaults, suite: String) {
    let suite = "CodexQuotaTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

/// 等待一次动态拉取结束（loading 复位）；测试中拉取很快，2 秒仅为异常兜底。
@MainActor
private func waitForFeedLoading(_ model: AppModel) async {
    let deadline = Date().addingTimeInterval(2)
    while model.isLoadingResetFeed, Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

/// 账号切换测试用的最小 QuotaProviding：动态是全局信息，额度部分不参与断言。
private actor EmptyQuotaProvider: QuotaProviding {
    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot {
        QuotaSnapshot(
            windows: [],
            additionalBucketCount: 0,
            resetCredits: nil,
            credits: nil,
            observedAt: Date(),
            source: .appServer,
            installation: nil
        )
    }

    func inspectInstallations() async -> [CodexInstallation] { [] }
}

@MainActor
@Test func panelAppearFetchesResetFeedAndStoresResult() async throws {
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let stub = StubResetFeedProvider([.success(.updated(makeFeedFixture(), etag: "\"v1\""))])
    let model = AppModel(
        defaults: isolated.defaults,
        resetFeedProvider: stub
    )
    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    #expect(model.resetFeed?.events.count == 6)
    #expect(model.resetFeedErrorMessage == nil)
    #expect(model.resetFeedFetchedAt != nil)
    #expect(await stub.callCount == 1)
}

@MainActor
@Test func throttlesNonForceRequestsWithinOneMinute() async throws {
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let stub = StubResetFeedProvider([.success(.updated(makeFeedFixture(), etag: nil))])
    let model = AppModel(defaults: isolated.defaults, resetFeedProvider: stub)

    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    // 60 秒内的自动路径请求被节流，不产生第二次网络调用。
    model.fetchResetFeed()
    model.fetchResetFeed()
    #expect(await stub.callCount == 1)
    // 手动刷新绕过节流。
    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    #expect(await stub.callCount == 2)
}

@MainActor
@Test func disabledFeedSettingMakesNoRequestsAndEnablingFetches() async throws {
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    isolated.defaults.set(false, forKey: "showTiboResetFeed")
    let stub = StubResetFeedProvider([.success(.updated(makeFeedFixture(), etag: nil))])
    let model = AppModel(defaults: isolated.defaults, resetFeedProvider: stub)

    model.fetchResetFeed(force: true)
    #expect(await stub.callCount == 0)
    #expect(model.resetFeed == nil)

    // 重新开启：didSet 立即拉取。
    model.showTiboResetFeed = true
    await waitForFeedLoading(model)
    #expect(await stub.callCount == 1)
    #expect(model.resetFeed != nil)
    #expect(isolated.defaults.bool(forKey: "showTiboResetFeed") == true)
}

@MainActor
@Test func feedFetchFailureKeepsPreviousDataAndSetsMessage() async throws {
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let stub = StubResetFeedProvider([
        .success(.updated(makeFeedFixture(), etag: nil)),
        .failure(StubFeedError())
    ])
    let model = AppModel(defaults: isolated.defaults, resetFeedProvider: stub)

    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    #expect(model.resetFeed != nil)

    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    // 失败不清空旧数据，错误信息单独呈现。
    #expect(model.resetFeed?.events.count == 6)
    #expect(model.resetFeedErrorMessage?.contains("网络不通") == true)
}

@MainActor
@Test func notModifiedResponseKeepsExistingFeed() async throws {
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    let stub = StubResetFeedProvider([
        .success(.updated(makeFeedFixture(), etag: "\"v1-abc\"")),
        .success(.notModified)
    ])
    let model = AppModel(defaults: isolated.defaults, resetFeedProvider: stub)

    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    let firstFetchedAt = model.resetFeedFetchedAt
    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)

    #expect(await stub.callCount == 2)
    #expect(await stub.receivedETags == [nil, "\"v1-abc\""])
    #expect(model.resetFeed?.events.count == 6)
    #expect(model.resetFeedErrorMessage == nil)
    #expect(model.resetFeedFetchedAt != firstFetchedAt)
}

@MainActor
@Test func resetFeedIsGlobalAndSurvivesAccountSwitch() async throws {
    let isolated = isolatedDefaults()
    defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
    isolated.defaults.set("/bin/echo", forKey: "selectedCodexExecutable")
    let quota = EmptyQuotaProvider()
    let stub = StubResetFeedProvider([.success(.updated(makeFeedFixture(), etag: nil))])
    let model = AppModel(
        provider: quota,
        defaults: isolated.defaults,
        resetFeedProvider: stub
    )

    model.fetchResetFeed(force: true)
    await waitForFeedLoading(model)
    #expect(model.resetFeed != nil)

    // 切换 Codex 账号不得清空与账号无关的 Tibo 动态。
    model.selectedInstallationID = "/bin/ls"
    #expect(model.resetFeed != nil)
}
