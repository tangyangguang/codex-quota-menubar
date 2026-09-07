import Foundation
import SQLite3
import Testing
@testable import CodexQuota

private func temporaryHistoryURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("CodexQuotaHistoryTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("history.sqlite3")
}

private func executeSQLite(_ database: OpaquePointer, _ sql: String) throws {
    let result = sqlite3_exec(database, sql, nil, nil, nil)
    if result != SQLITE_OK {
        struct SQLiteTestError: Error {}
        throw SQLiteTestError()
    }
}

private func historySnapshot(
    observedAt: Date,
    remaining: Double,
    resetsAt: Date,
    source: QuotaSnapshot.Source = .appServer,
    email: String = "person@example.com",
    credits: CreditsInfo? = nil,
    label: String = "Codex Weekly"
) -> QuotaSnapshot {
    QuotaSnapshot(
        windows: [
            RateWindow(
                usedPercent: 100 - remaining,
                windowMinutes: 10_080,
                resetsAt: resetsAt,
                kind: .weekly,
                limitID: "codex",
                label: label,
                role: .primary
            )
        ],
        additionalBucketCount: 1,
        resetCredits: nil,
        credits: credits,
        observedAt: observedAt,
        source: source,
        installation: CodexInstallation(
            path: "/test/codex",
            displayName: "Test Codex",
            accountEmail: email,
            planType: "pro",
            accountType: "chatgpt"
        )
    )
}

@Test func historyChartScaleShowsSmallChangesWithoutLosingPercentContext() {
    #expect(HistoryChartScale.domain(values: [96, 95, 100], focused: true) == 90...100)
    #expect(HistoryChartScale.domain(values: [42, 43], focused: true) == 35...45)
    #expect(HistoryChartScale.domain(values: [96, 100], focused: false) == 0...100)
    #expect(HistoryChartScale.domain(values: [], focused: true) == 0...100)
}

@Test func resetDetectorIgnoresRollingResetTimestamps() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(ResetObservationDetector.reason(
        previousObservedAt: start,
        currentObservedAt: start.addingTimeInterval(60),
        previousRemaining: 95,
        currentRemaining: 95,
        previousResetsAt: start,
        currentResetsAt: start.addingTimeInterval(60),
        windowMinutes: 300
    ) == nil)
    #expect(ResetObservationDetector.reason(
        previousObservedAt: start,
        currentObservedAt: start.addingTimeInterval(60),
        previousRemaining: 12,
        currentRemaining: 100,
        previousResetsAt: start,
        currentResetsAt: start.addingTimeInterval(300 * 60),
        windowMinutes: 300
    ) == .both)
    #expect(ResetObservationDetector.reason(
        previousObservedAt: start,
        currentObservedAt: start.addingTimeInterval(60),
        previousRemaining: 50,
        currentRemaining: 55,
        previousResetsAt: start,
        currentResetsAt: start,
        windowMinutes: 10_080
    ) == .quotaIncreased)
    #expect(ResetObservationDetector.reason(
        previousObservedAt: start,
        currentObservedAt: start.addingTimeInterval(4 * 60 * 60),
        previousRemaining: 95,
        currentRemaining: 95,
        previousResetsAt: start.addingTimeInterval(300),
        currentResetsAt: start.addingTimeInterval(300 + 4 * 60 * 60),
        windowMinutes: 300
    ) == nil)
}

@Test func historyMigrationBackfillsOnlyRealResetTransitions() async throws {
    let url = try temporaryHistoryURL()
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    let opened = try #require(database)
    try executeSQLite(opened, """
        CREATE TABLE snapshots(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            account_key TEXT NOT NULL,
            observed_at REAL NOT NULL,
            plan_type TEXT,
            source TEXT NOT NULL
        );
        CREATE TABLE window_samples(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            snapshot_id INTEGER NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
            stream_id TEXT NOT NULL,
            limit_id TEXT,
            limit_name TEXT,
            role TEXT NOT NULL,
            kind TEXT NOT NULL,
            window_minutes REAL NOT NULL,
            used_percent REAL NOT NULL,
            remaining_percent REAL NOT NULL,
            resets_at REAL NOT NULL
        );
        INSERT INTO snapshots VALUES(1, 'account', 1800000000, 'pro', 'Codex 服务');
        INSERT INTO snapshots VALUES(2, 'account', 1800000060, 'pro', 'Codex 服务');
        INSERT INTO window_samples VALUES(1, 1, 'fixed:primary:300', 'fixed', 'Fixed', 'primary', 'short', 300, 90, 10, 1800000030);
        INSERT INTO window_samples VALUES(2, 2, 'fixed:primary:300', 'fixed', 'Fixed', 'primary', 'short', 300, 0, 100, 1800018030);
        INSERT INTO window_samples VALUES(3, 1, 'rolling:primary:300', 'rolling', 'Rolling', 'primary', 'short', 300, 5, 95, 1800000300);
        INSERT INTO window_samples VALUES(4, 2, 'rolling:primary:300', 'rolling', 'Rolling', 'primary', 'short', 300, 5, 95, 1800000360);
        PRAGMA user_version=1;
        """)
    sqlite3_close(opened)

    let store = try QuotaHistoryStore(databaseURL: url)
    let observations = try await store.resetObservations(
        accountKey: "account",
        since: Date(timeIntervalSince1970: 1_799_999_999),
        until: Date(timeIntervalSince1970: 1_800_000_061)
    )
    #expect(observations.count == 1)
    #expect(observations[0].streamID == "fixed:primary:300")
    #expect(observations[0].reason == .both)
}

/// 回填是 INSERT OR IGNORE，幂等，无法从结果行数判断“是否重跑”；
/// 可观测的门控事实是：迁移完成后 user_version 被写为 3，
/// 而旧版本库（user_version=1）升级时回填确实执行一次。
@Test func migrationSetsUserVersionThree() async throws {
    let url = try temporaryHistoryURL()
    let store = try QuotaHistoryStore(databaseURL: url)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    try await store.record(snapshot: historySnapshot(
        observedAt: start,
        remaining: 10,
        resetsAt: start.addingTimeInterval(300)
    ))
    // 重新打开同一数据库不应报错（门控路径被执行）。
    _ = try QuotaHistoryStore(databaseURL: url)

    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    let opened = try #require(database)
    defer { sqlite3_close(opened) }
    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(opened, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK)
    let prepared = try #require(statement)
    defer { sqlite3_finalize(prepared) }
    #expect(sqlite3_step(prepared) == SQLITE_ROW)
    #expect(sqlite3_column_int64(prepared, 0) == 3)
}

@Test func historyRecordsEverySuccessfulRefresh() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let reset = start.addingTimeInterval(3_600)
    let first = historySnapshot(observedAt: start, remaining: 80, resetsAt: reset)
    let second = historySnapshot(observedAt: start.addingTimeInterval(30), remaining: 80, resetsAt: reset)

    try await store.record(snapshot: first)
    try await store.record(snapshot: second)

    let key = HistoryAccountKey.make(for: try #require(first.installation))
    let streams = try await store.streams(accountKey: key)
    let points = try await store.points(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31),
        maximumPointsPerStream: 100
    )
    #expect(streams.count == 1)
    #expect(streams[0].displayName == "Codex Weekly · 周窗口")
    #expect(points.count == 2)
    #expect(points.allSatisfy { $0.remainingPercent == 80 })

    let coverage = try await store.coverage(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31)
    )
    #expect(coverage.snapshotCount == 2)
    #expect(coverage.sampleCount == 2)
    #expect(coverage.maximumGap == 30)

    let firstPage = try await store.rawSamples(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31),
        limit: 1
    )
    #expect(firstPage.samples.count == 1)
    #expect(firstPage.samples[0].observedAt == start.addingTimeInterval(30))
    let cursor = try #require(firstPage.nextCursor)
    let secondPage = try await store.rawSamples(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31),
        before: cursor,
        limit: 1
    )
    #expect(secondPage.samples.count == 1)
    #expect(secondPage.samples[0].observedAt == start)
    #expect(secondPage.nextCursor == nil)
}

@Test func historyStreamMetadataUsesMostRecentSample() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let first = historySnapshot(
        observedAt: start,
        remaining: 80,
        resetsAt: start.addingTimeInterval(3_600),
        label: "Old Label"
    )
    let second = historySnapshot(
        observedAt: start.addingTimeInterval(30),
        remaining: 79,
        resetsAt: start.addingTimeInterval(3_600),
        label: "Current Label"
    )
    try await store.record(snapshot: first)
    try await store.record(snapshot: second)

    let key = HistoryAccountKey.make(for: try #require(first.installation))
    let streams = try await store.streams(accountKey: key)
    #expect(streams.map(\.limitName) == ["Current Label"])
}

@Test func rawChartQueryKeepsMultipleSuccessfulRefreshesWithinOneSecond() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let reset = start.addingTimeInterval(3_600)
    let first = historySnapshot(observedAt: start, remaining: 80, resetsAt: reset)
    let second = historySnapshot(observedAt: start.addingTimeInterval(0.5), remaining: 79, resetsAt: reset)
    try await store.record(snapshot: first)
    try await store.record(snapshot: second)
    let key = HistoryAccountKey.make(for: try #require(first.installation))
    let points = try await store.points(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(1),
        maximumPointsPerStream: nil
    )
    #expect(points.count == 2)
    #expect(points.map(\.remainingPercent) == [80, 79])
}

@Test func historySeparatesAccountsWithoutStoringEmailAsKey() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let observed = Date(timeIntervalSince1970: 1_800_000_000)
    let first = historySnapshot(
        observedAt: observed,
        remaining: 70,
        resetsAt: observed.addingTimeInterval(3_600),
        email: "first@example.com"
    )
    let second = historySnapshot(
        observedAt: observed,
        remaining: 40,
        resetsAt: observed.addingTimeInterval(3_600),
        email: "second@example.com"
    )
    try await store.record(snapshot: first)
    try await store.record(snapshot: second)

    let firstKey = HistoryAccountKey.make(for: try #require(first.installation))
    let secondKey = HistoryAccountKey.make(for: try #require(second.installation))
    #expect(firstKey != secondKey)
    #expect(!firstKey.contains("@"))

    let firstPoints = try await store.points(
        accountKey: firstKey,
        since: observed.addingTimeInterval(-1),
        until: observed.addingTimeInterval(1)
    )
    let secondPoints = try await store.points(
        accountKey: secondKey,
        since: observed.addingTimeInterval(-1),
        until: observed.addingTimeInterval(1)
    )
    #expect(firstPoints.map(\.remainingPercent) == [70])
    #expect(secondPoints.map(\.remainingPercent) == [40])
}

@Test func historyIgnoresLocalFallbackSnapshots() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let observed = Date(timeIntervalSince1970: 1_800_000_000)
    let snapshot = historySnapshot(
        observedAt: observed,
        remaining: 70,
        resetsAt: observed.addingTimeInterval(3_600),
        source: .sessionLog
    )
    try await store.record(snapshot: snapshot)
    let key = HistoryAccountKey.make(for: try #require(snapshot.installation))
    #expect(try await store.streams(accountKey: key).isEmpty)
}

@Test func historyMarksObservedResetWhenServerResetChanges() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let oldReset = start.addingTimeInterval(30)
    let newReset = start.addingTimeInterval(7 * 24 * 60 * 60)
    let first = historySnapshot(observedAt: start, remaining: 10, resetsAt: oldReset)
    let second = historySnapshot(
        observedAt: start.addingTimeInterval(30),
        remaining: 100,
        resetsAt: newReset
    )
    try await store.record(snapshot: first)
    try await store.record(snapshot: second)

    let key = HistoryAccountKey.make(for: try #require(first.installation))
    let points = try await store.points(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31),
        maximumPointsPerStream: 100
    )
    #expect(points.count == 2)

    let observations = try await store.resetObservations(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31)
    )
    #expect(observations.count == 1)
    #expect(observations[0].reason == .both)
    #expect(observations[0].intervalStart == start)
    #expect(observations[0].intervalEnd == start.addingTimeInterval(30))
    #expect(observations[0].previousRemainingPercent == 10)
    #expect(observations[0].currentRemainingPercent == 100)
}

@Test func rollingResetTimestampDoesNotCreateResetObservation() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let first = historySnapshot(
        observedAt: start,
        remaining: 95,
        resetsAt: start.addingTimeInterval(300)
    )
    let second = historySnapshot(
        observedAt: start.addingTimeInterval(60),
        remaining: 95,
        resetsAt: start.addingTimeInterval(360)
    )
    try await store.record(snapshot: first)
    try await store.record(snapshot: second)
    let key = HistoryAccountKey.make(for: try #require(first.installation))
    let observations = try await store.resetObservations(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(61)
    )
    #expect(observations.isEmpty)
}

@Test func historyRecordsCreditsSeparatelyAndPreservesZero() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let reset = start.addingTimeInterval(3_600)
    let first = historySnapshot(
        observedAt: start,
        remaining: 0,
        resetsAt: reset,
        credits: CreditsInfo(hasCredits: true, unlimited: false, balance: "38.50")
    )
    let second = historySnapshot(
        observedAt: start.addingTimeInterval(30),
        remaining: 0,
        resetsAt: reset,
        credits: CreditsInfo(hasCredits: true, unlimited: false, balance: "0")
    )
    try await store.record(snapshot: first)
    try await store.record(snapshot: second)

    let key = HistoryAccountKey.make(for: try #require(first.installation))
    let points = try await store.creditsPoints(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31)
    )
    #expect(points.map(\.balance) == ["38.50", "0"])
    #expect(points.map(\.numericBalance) == [38.5, 0])

    let coverage = try await store.creditsCoverage(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31)
    )
    #expect(coverage.snapshotCount == 2)
    #expect(coverage.sampleCount == 2)
    #expect(coverage.maximumGap == 30)

    let firstPage = try await store.rawCreditsSamples(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31),
        limit: 1
    )
    #expect(firstPage.samples.map(\.balance) == ["0"])
    let cursor = try #require(firstPage.nextCursor)
    let secondPage = try await store.rawCreditsSamples(
        accountKey: key,
        since: start.addingTimeInterval(-1),
        until: start.addingTimeInterval(31),
        before: cursor,
        limit: 1
    )
    #expect(secondPage.samples.map(\.balance) == ["38.50"])
    #expect(secondPage.nextCursor == nil)
}

@Test func historyCanClearOneAccount() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let observed = Date(timeIntervalSince1970: 1_800_000_000)
    let snapshot = historySnapshot(
        observedAt: observed,
        remaining: 50,
        resetsAt: observed.addingTimeInterval(3_600)
    )
    try await store.record(snapshot: snapshot)
    let key = HistoryAccountKey.make(for: try #require(snapshot.installation))
    #expect(await store.databaseSizeBytes() > 0)
    try await store.clear(accountKey: key)
    #expect(try await store.streams(accountKey: key).isEmpty)
}

@Test func latestSnapshotRestoresOfflineCache() async throws {
    let store = try QuotaHistoryStore(databaseURL: temporaryHistoryURL())
    let observed = Date(timeIntervalSince1970: 1_800_000_000)
    let reset = observed.addingTimeInterval(3_600)
    let snapshot = historySnapshot(
        observedAt: observed,
        remaining: 42,
        resetsAt: reset,
        credits: CreditsInfo(hasCredits: true, unlimited: false, balance: "12.5")
    )
    try await store.record(snapshot: snapshot)
    let key = HistoryAccountKey.make(for: try #require(snapshot.installation))

    let restored = try #require(try await store.latestSnapshot(accountKey: key))

    // 还原的是历史缓存而非实时数据
    #expect(restored.source == .historyCache)
    #expect(restored.observedAt == observed)
    #expect(restored.installation?.planType == "pro")
    // 窗口数据完整
    #expect(restored.windows.count == 1)
    let window = try #require(restored.windows.first)
    #expect(window.remainingPercent == 42)
    #expect(window.kind == .weekly)
    #expect(window.label == "Codex Weekly")
    // 额度券还原
    #expect(restored.credits?.numericBalance == 12.5)

    // 没有记录过的账号返回 nil
    #expect(try await store.latestSnapshot(accountKey: "nonexistent") == nil)
}
