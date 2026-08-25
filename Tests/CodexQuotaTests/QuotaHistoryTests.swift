import Foundation
import Testing
@testable import CodexQuota

private func temporaryHistoryURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("CodexQuotaHistoryTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("history.sqlite3")
}

private func historySnapshot(
    observedAt: Date,
    remaining: Double,
    resetsAt: Date,
    source: QuotaSnapshot.Source = .appServer,
    email: String = "person@example.com"
) -> QuotaSnapshot {
    QuotaSnapshot(
        windows: [
            RateWindow(
                usedPercent: 100 - remaining,
                windowMinutes: 10_080,
                resetsAt: resetsAt,
                kind: .weekly,
                limitID: "codex",
                label: "Codex Weekly",
                role: .primary
            )
        ],
        additionalBucketCount: 1,
        resetCredits: nil,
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
    #expect(streams[0].displayName == "Codex Weekly")
    #expect(points.count == 2)
    #expect(points.allSatisfy { $0.remainingPercent == 80 })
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
    #expect(points[0].resetObserved == false)
    #expect(points[1].resetObserved == true)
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
