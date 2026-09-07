import CryptoKit
import Foundation
import SQLite3

struct HistoryStream: Identifiable, Equatable, Sendable {
    let id: String
    let limitName: String?
    let role: RateWindowRole
    let kind: RateWindowKind
    let windowMinutes: Double

    var displayName: String {
        let period = kind.displayName(windowMinutes: windowMinutes)
        guard let limitName, !limitName.isEmpty else { return period }
        return "\(limitName) · \(period)"
    }
}

enum HistoryChartScale {
    static func domain(values: [Double], focused: Bool) -> ClosedRange<Double> {
        guard focused, let minimum = values.min(), let maximum = values.max() else { return 0...100 }
        var lower = max(0, floor(minimum - 3))
        var upper = min(100, ceil(maximum + 2))
        if upper - lower < 10 {
            lower = max(0, upper - 10)
            upper = min(100, max(upper, lower + 10))
        }
        return lower...upper
    }
}

enum HistoryDataKind: String, CaseIterable, Identifiable, Sendable {
    case windows
    case credits

    var id: String { rawValue }

    var label: String {
        switch self {
        case .windows: return "额度窗口"
        case .credits: return "Credits"
        }
    }
}

enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case day
    case week
    case month
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .day: return "24 小时"
        case .week: return "7 天"
        case .month: return "30 天"
        case .all: return "全部"
        }
    }

    /// 图表像素宽度远小于原始刷新次数。所有范围都限制每条曲线的绘制点数，
    /// 避免 Swift Charts 在鼠标选取时反复布局数万条 mark；原始记录仍完整保存在数据库中。
    var maximumChartPointsPerStream: Int {
        600
    }

    func startDate(now: Date, earliest: Date?) -> Date {
        switch self {
        case .day: return now.addingTimeInterval(-24 * 60 * 60)
        case .week: return now.addingTimeInterval(-7 * 24 * 60 * 60)
        case .month: return now.addingTimeInterval(-30 * 24 * 60 * 60)
        case .all: return earliest ?? now.addingTimeInterval(-24 * 60 * 60)
        }
    }
}

enum ResetObservationReason: String, Equatable, Sendable {
    case quotaIncreased = "quota_increased"
    case scheduleRolled = "schedule_rolled"
    case both

    var displayName: String {
        switch self {
        case .quotaIncreased: return "额度回升"
        case .scheduleRolled: return "重置周期切换"
        case .both: return "额度回升并切换周期"
        }
    }
}

struct ResetObservation: Identifiable, Equatable, Sendable {
    let id: Int64
    let streamID: String
    let intervalStart: Date
    let intervalEnd: Date
    let scheduledAt: Date
    let previousRemainingPercent: Double
    let currentRemainingPercent: Double
    let previousResetsAt: Date
    let currentResetsAt: Date
    let reason: ResetObservationReason

    var observationPrecision: TimeInterval {
        max(0, intervalEnd.timeIntervalSince(intervalStart))
    }

    var scheduledTimeFallsInsideInterval: Bool {
        scheduledAt >= intervalStart && scheduledAt <= intervalEnd
    }
}

enum ResetObservationDetector {
    static func reason(
        previousObservedAt: Date,
        currentObservedAt: Date,
        previousRemaining: Double,
        currentRemaining: Double,
        previousResetsAt: Date,
        currentResetsAt: Date,
        windowMinutes: Double
    ) -> ResetObservationReason? {
        // 剩余额度正常只会下降；任何超过小数噪声的回升都值得记录，但 UI 不把它武断称为重置。
        let quotaIncreased = currentRemaining > previousRemaining + 0.01
        // 某些滚动窗口的 resetsAt 会随每次刷新平移。只有跨越至少半个窗口，才视为周期切换。
        let scheduleDelta = currentResetsAt.timeIntervalSince(previousResetsAt)
        let observationDelta = max(0, currentObservedAt.timeIntervalSince(previousObservedAt))
        let followsObservation = abs(scheduleDelta - observationDelta) <= max(5, observationDelta * 0.05)
        let scheduleRolled = !followsObservation
            && scheduleDelta >= max(60, windowMinutes * 60 * 0.5)
        switch (quotaIncreased, scheduleRolled) {
        case (true, true): return .both
        case (true, false): return .quotaIncreased
        case (false, true): return .scheduleRolled
        case (false, false): return nil
        }
    }
}

struct HistoryCoverage: Equatable, Sendable {
    let snapshotCount: Int
    let sampleCount: Int
    let firstObservedAt: Date?
    let lastObservedAt: Date?
    let maximumGap: TimeInterval
}

struct RawHistorySample: Identifiable, Equatable, Sendable {
    let id: Int64
    let snapshotID: Int64
    let streamID: String
    let observedAt: Date
    let remainingPercent: Double
    let usedPercent: Double
    let resetsAt: Date
}

struct RawHistoryCursor: Equatable, Sendable {
    let observedAt: Date
    let sampleID: Int64
}

struct RawHistoryPage: Equatable, Sendable {
    let samples: [RawHistorySample]
    let nextCursor: RawHistoryCursor?
}

struct CreditsHistoryPoint: Identifiable, Equatable, Sendable {
    let id: Int64
    let snapshotID: Int64
    let observedAt: Date
    let hasCredits: Bool
    let unlimited: Bool
    let balance: String?
    let numericBalance: Double?
}

struct CreditsHistoryPage: Equatable, Sendable {
    let samples: [CreditsHistoryPoint]
    let nextCursor: RawHistoryCursor?
}

struct HistoryPoint: Identifiable, Equatable, Sendable {
    let id: Int64
    let streamID: String
    let observedAt: Date
    let remainingPercent: Double
    let usedPercent: Double
    let resetsAt: Date
}

enum QuotaHistoryError: LocalizedError, Sendable {
    case open(String)
    case execute(String)
    case prepare(String)

    var errorDescription: String? {
        switch self {
        case .open(let message): return "无法打开历史数据库：\(message)"
        case .execute(let message): return "历史数据库操作失败：\(message)"
        case .prepare(let message): return "历史数据库查询失败：\(message)"
        }
    }
}

private final class SQLiteConnection: @unchecked Sendable {
    let handle: OpaquePointer

    init(handle: OpaquePointer) {
        self.handle = handle
    }

    deinit {
        sqlite3_close(handle)
    }
}

enum HistoryAccountKey {
    static func make(for installation: CodexInstallation) -> String {
        let identity: String
        if let email = installation.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
           !email.isEmpty {
            identity = "\(installation.accountType ?? "chatgpt")|\(email.lowercased())"
        } else {
            identity = [
                installation.accountType ?? "unknown",
                installation.credentialSource ?? "",
                installation.path
            ].joined(separator: "|")
        }
        let digest = SHA256.hash(data: Data(identity.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

actor QuotaHistoryStore {
    static var defaultDatabaseURL: URL {
        let root = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return root
            .appendingPathComponent("CodexQuota", isDirectory: true)
            .appendingPathComponent("history.sqlite3")
    }

    private struct StoredSample {
        let id: Int64
        let observedAt: Date
        let remainingPercent: Double
        let resetsAt: Date
    }

    private let databaseURL: URL
    private let connection: SQLiteConnection

    init(databaseURL: URL = QuotaHistoryStore.defaultDatabaseURL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var opened: OpaquePointer?
        let result = sqlite3_open_v2(
            databaseURL.path,
            &opened,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard result == SQLITE_OK, let opened else {
            let message = opened.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            if let opened { sqlite3_close(opened) }
            throw QuotaHistoryError.open(message)
        }
        do {
            try Self.configureAndMigrate(opened)
        } catch {
            sqlite3_close(opened)
            throw error
        }
        connection = SQLiteConnection(handle: opened)
    }

    /// 读取当前数据库 schema 版本；全新数据库为 0。
    private static func userVersion(_ db: OpaquePointer) throws -> Int {
        let statement = try prepare(db, sql: "PRAGMA user_version")
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func record(snapshot: QuotaSnapshot) throws {
        guard snapshot.source == .appServer,
              let installation = snapshot.installation,
              !snapshot.windows.isEmpty
        else { return }
        try record(snapshot: snapshot, accountKey: HistoryAccountKey.make(for: installation))
    }

    func record(snapshot: QuotaSnapshot, accountKey: String) throws {
        guard snapshot.source == .appServer, !snapshot.windows.isEmpty else { return }
        let db = try requireDatabase()
        try Self.execute(db, sql: "BEGIN IMMEDIATE TRANSACTION")
        do {
            let insertSnapshot = try Self.prepare(
                db,
                sql: """
                INSERT INTO snapshots(account_key, observed_at, plan_type, source)
                VALUES (?, ?, ?, ?)
                """
            )
            defer { sqlite3_finalize(insertSnapshot) }
            Self.bind(accountKey, to: 1, in: insertSnapshot)
            sqlite3_bind_double(insertSnapshot, 2, snapshot.observedAt.timeIntervalSince1970)
            Self.bind(snapshot.installation?.planType, to: 3, in: insertSnapshot)
            Self.bind(snapshot.source.rawValue, to: 4, in: insertSnapshot)
            try Self.stepDone(db, statement: insertSnapshot)
            let snapshotID = sqlite3_last_insert_rowid(db)

            let insertWindow = try Self.prepare(
                db,
                sql: """
                INSERT INTO window_samples(
                    snapshot_id, stream_id, limit_id, limit_name, role, kind,
                    window_minutes, used_percent, remaining_percent, resets_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """
            )
            defer { sqlite3_finalize(insertWindow) }
            for window in snapshot.windows {
                let previous = try Self.latestSample(
                    db,
                    accountKey: accountKey,
                    streamID: window.streamID
                )
                sqlite3_reset(insertWindow)
                sqlite3_clear_bindings(insertWindow)
                sqlite3_bind_int64(insertWindow, 1, snapshotID)
                Self.bind(window.streamID, to: 2, in: insertWindow)
                Self.bind(window.limitID, to: 3, in: insertWindow)
                Self.bind(window.label, to: 4, in: insertWindow)
                Self.bind(window.role.rawValue, to: 5, in: insertWindow)
                Self.bind(window.kind.rawValue, to: 6, in: insertWindow)
                sqlite3_bind_double(insertWindow, 7, window.windowMinutes)
                sqlite3_bind_double(insertWindow, 8, window.usedPercent)
                sqlite3_bind_double(insertWindow, 9, window.remainingPercent)
                sqlite3_bind_double(insertWindow, 10, window.resetsAt.timeIntervalSince1970)
                try Self.stepDone(db, statement: insertWindow)
                let currentSampleID = sqlite3_last_insert_rowid(db)
                if let previous,
                   let reason = ResetObservationDetector.reason(
                    previousObservedAt: previous.observedAt,
                    currentObservedAt: snapshot.observedAt,
                    previousRemaining: previous.remainingPercent,
                    currentRemaining: window.remainingPercent,
                    previousResetsAt: previous.resetsAt,
                    currentResetsAt: window.resetsAt,
                    windowMinutes: window.windowMinutes
                   ) {
                    try Self.insertResetObservation(
                        db,
                        accountKey: accountKey,
                        streamID: window.streamID,
                        previous: previous,
                        currentSampleID: currentSampleID,
                        currentObservedAt: snapshot.observedAt,
                        currentRemaining: window.remainingPercent,
                        currentResetsAt: window.resetsAt,
                        reason: reason
                    )
                }
            }
            if let credits = snapshot.credits {
                let insertCredits = try Self.prepare(
                    db,
                    sql: """
                    INSERT INTO credit_samples(
                        snapshot_id, has_credits, unlimited, balance_text, balance_value
                    ) VALUES (?, ?, ?, ?, ?)
                    """
                )
                defer { sqlite3_finalize(insertCredits) }
                sqlite3_bind_int64(insertCredits, 1, snapshotID)
                sqlite3_bind_int(insertCredits, 2, credits.hasCredits ? 1 : 0)
                sqlite3_bind_int(insertCredits, 3, credits.unlimited ? 1 : 0)
                Self.bind(credits.balance, to: 4, in: insertCredits)
                if let balance = credits.numericBalance {
                    sqlite3_bind_double(insertCredits, 5, balance)
                } else {
                    sqlite3_bind_null(insertCredits, 5)
                }
                try Self.stepDone(db, statement: insertCredits)
            }
            try Self.execute(db, sql: "COMMIT")
        } catch {
            try? Self.execute(db, sql: "ROLLBACK")
            throw error
        }
    }

    func streams(accountKey: String) throws -> [HistoryStream] {
        let db = try requireDatabase()
        let statement = try Self.prepare(
            db,
            sql: """
            WITH ranked AS (
                SELECT
                    ws.stream_id, ws.limit_name, ws.role, ws.kind, ws.window_minutes,
                    ROW_NUMBER() OVER (
                        PARTITION BY ws.stream_id
                        ORDER BY s.observed_at DESC, ws.id DESC
                    ) AS row_number
                FROM window_samples ws
                JOIN snapshots s ON s.id = ws.snapshot_id
                WHERE s.account_key = ?
            )
            SELECT stream_id, limit_name, role, kind, window_minutes
            FROM ranked
            WHERE row_number = 1
            ORDER BY window_minutes ASC, stream_id ASC
            """
        )
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        var values: [HistoryStream] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let streamID = Self.text(statement, column: 0),
               let roleRaw = Self.text(statement, column: 2),
               let role = RateWindowRole(rawValue: roleRaw),
               let kindRaw = Self.text(statement, column: 3),
               let kind = RateWindowKind(rawValue: kindRaw) {
                values.append(HistoryStream(
                    id: streamID,
                    limitName: Self.text(statement, column: 1),
                    role: role,
                    kind: kind,
                    windowMinutes: sqlite3_column_double(statement, 4)
                ))
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        return values
    }

    /// 还原该账号最近一次成功记录的快照（含窗口/额度券/观测时间/套餐）。
    /// 用于离线/刷新失败时展示已有数据，source 标记为历史缓存。
    func latestSnapshot(accountKey: String) throws -> QuotaSnapshot? {
        let db = try requireDatabase()

        // 1) 最近一条快照
        let snapshotStmt = try Self.prepare(
            db,
            sql: """
            SELECT id, observed_at, plan_type FROM snapshots
            WHERE account_key = ?
            ORDER BY observed_at DESC, id DESC LIMIT 1
            """
        )
        defer { sqlite3_finalize(snapshotStmt) }
        Self.bind(accountKey, to: 1, in: snapshotStmt)
        guard sqlite3_step(snapshotStmt) == SQLITE_ROW else {
            return nil
        }
        let snapshotID = sqlite3_column_int64(snapshotStmt, 0)
        let observedAt = Date(timeIntervalSince1970: sqlite3_column_double(snapshotStmt, 1))
        let planType = Self.text(snapshotStmt, column: 2)

        // 2) 该快照的全部窗口
        let windowStmt = try Self.prepare(
            db,
            sql: """
            SELECT stream_id, limit_id, limit_name, role, kind,
                   window_minutes, used_percent, remaining_percent, resets_at
            FROM window_samples WHERE snapshot_id = ?
            """
        )
        defer { sqlite3_finalize(windowStmt) }
        sqlite3_bind_int64(windowStmt, 1, snapshotID)
        var windows: [RateWindow] = []
        var result = sqlite3_step(windowStmt)
        while result == SQLITE_ROW {
            if let roleRaw = Self.text(windowStmt, column: 3),
               let role = RateWindowRole(rawValue: roleRaw),
               let kindRaw = Self.text(windowStmt, column: 4),
               let kind = RateWindowKind(rawValue: kindRaw) {
                windows.append(RateWindow(
                    usedPercent: sqlite3_column_double(windowStmt, 6),
                    windowMinutes: sqlite3_column_double(windowStmt, 5),
                    resetsAt: Date(timeIntervalSince1970: sqlite3_column_double(windowStmt, 8)),
                    kind: kind,
                    limitID: Self.text(windowStmt, column: 1),
                    label: Self.text(windowStmt, column: 2),
                    role: role
                ))
            }
            result = sqlite3_step(windowStmt)
        }
        guard result == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        guard !windows.isEmpty else { return nil }
        windows.sort { $0.windowMinutes > $1.windowMinutes }

        // 3) 该快照的额度券
        var credits: CreditsInfo?
        let creditStmt = try Self.prepare(
            db,
            sql: """
            SELECT has_credits, unlimited, balance_text FROM credit_samples
            WHERE snapshot_id = ? LIMIT 1
            """
        )
        defer { sqlite3_finalize(creditStmt) }
        sqlite3_bind_int64(creditStmt, 1, snapshotID)
        if sqlite3_step(creditStmt) == SQLITE_ROW {
            credits = CreditsInfo(
                hasCredits: sqlite3_column_int(creditStmt, 0) != 0,
                unlimited: sqlite3_column_int(creditStmt, 1) != 0,
                balance: Self.text(creditStmt, column: 2)
            )
        }

        // 4) 组装安装信息（离线时只有套餐；邮箱/路径无法从历史还原）
        var installation = CodexInstallation(path: "", displayName: "")
        installation.planType = planType
        installation.accountType = "chatgpt"

        return QuotaSnapshot(
            windows: windows,
            additionalBucketCount: 0,
            resetCredits: nil,
            credits: credits,
            observedAt: observedAt,
            source: .historyCache,
            installation: installation
        )
    }

    func earliestDate(accountKey: String) throws -> Date? {
        let db = try requireDatabase()
        let statement = try Self.prepare(
            db,
            sql: "SELECT MIN(observed_at) FROM snapshots WHERE account_key = ?"
        )
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else {
            if result == SQLITE_DONE { return nil }
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(statement, 0))
    }

    func coverage(
        accountKey: String,
        since: Date,
        until: Date = Date()
    ) throws -> HistoryCoverage {
        let db = try requireDatabase()
        let statement = try Self.prepare(db, sql: """
            WITH filtered AS (
                SELECT id, observed_at
                FROM snapshots
                WHERE account_key = ? AND observed_at >= ? AND observed_at <= ?
            ), gaps AS (
                SELECT observed_at - LAG(observed_at) OVER (ORDER BY observed_at, id) AS gap
                FROM filtered
            )
            SELECT
                (SELECT COUNT(*) FROM filtered),
                (SELECT COUNT(*) FROM window_samples ws JOIN filtered f ON f.id = ws.snapshot_id),
                (SELECT MIN(observed_at) FROM filtered),
                (SELECT MAX(observed_at) FROM filtered),
                COALESCE((SELECT MAX(gap) FROM gaps), 0)
            """)
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, until.timeIntervalSince1970)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        let first = sqlite3_column_type(statement, 2) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
        let last = sqlite3_column_type(statement, 3) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
        return HistoryCoverage(
            snapshotCount: Int(sqlite3_column_int64(statement, 0)),
            sampleCount: Int(sqlite3_column_int64(statement, 1)),
            firstObservedAt: first,
            lastObservedAt: last,
            maximumGap: sqlite3_column_double(statement, 4)
        )
    }

    func rawSamples(
        accountKey: String,
        since: Date,
        until: Date = Date(),
        before cursor: RawHistoryCursor? = nil,
        limit: Int = 500
    ) throws -> RawHistoryPage {
        let db = try requireDatabase()
        let statement = try Self.prepare(db, sql: """
            SELECT
                ws.id, s.id, ws.stream_id, s.observed_at,
                ws.remaining_percent, ws.used_percent, ws.resets_at
            FROM window_samples ws
            JOIN snapshots s ON s.id = ws.snapshot_id
            WHERE s.account_key = ?
              AND s.observed_at >= ?
              AND s.observed_at <= ?
              AND (
                    ? IS NULL
                 OR s.observed_at < ?
                 OR (s.observed_at = ? AND ws.id < ?)
              )
            ORDER BY s.observed_at DESC, ws.id DESC
            LIMIT ?
            """)
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, until.timeIntervalSince1970)
        if let cursor {
            sqlite3_bind_double(statement, 4, cursor.observedAt.timeIntervalSince1970)
            sqlite3_bind_double(statement, 5, cursor.observedAt.timeIntervalSince1970)
            sqlite3_bind_double(statement, 6, cursor.observedAt.timeIntervalSince1970)
            sqlite3_bind_int64(statement, 7, cursor.sampleID)
        } else {
            sqlite3_bind_null(statement, 4)
            sqlite3_bind_null(statement, 5)
            sqlite3_bind_null(statement, 6)
            sqlite3_bind_null(statement, 7)
        }
        let requestedLimit = max(1, limit)
        sqlite3_bind_int(statement, 8, Int32(min(Int(Int32.max), requestedLimit + 1)))

        var values: [RawHistorySample] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let streamID = Self.text(statement, column: 2) {
                values.append(RawHistorySample(
                    id: sqlite3_column_int64(statement, 0),
                    snapshotID: sqlite3_column_int64(statement, 1),
                    streamID: streamID,
                    observedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                    remainingPercent: sqlite3_column_double(statement, 4),
                    usedPercent: sqlite3_column_double(statement, 5),
                    resetsAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
                ))
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        let hasMore = values.count > requestedLimit
        if hasMore { values.removeLast(values.count - requestedLimit) }
        let nextCursor = hasMore ? values.last.map {
            RawHistoryCursor(observedAt: $0.observedAt, sampleID: $0.id)
        } : nil
        return RawHistoryPage(samples: values, nextCursor: nextCursor)
    }

    func points(
        accountKey: String,
        since: Date,
        until: Date = Date(),
        maximumPointsPerStream: Int? = 1_500
    ) throws -> [HistoryPoint] {
        let db = try requireDatabase()
        let statement: OpaquePointer
        if let maximumPointsPerStream {
            let duration = max(1, until.timeIntervalSince(since))
            let bucketWidth = max(1, duration / Double(max(1, maximumPointsPerStream)))
            statement = try Self.prepare(db, sql: """
                WITH ranked AS (
                    SELECT
                        ws.id, ws.stream_id, s.observed_at, ws.remaining_percent,
                        ws.used_percent, ws.resets_at,
                        ROW_NUMBER() OVER (
                            PARTITION BY ws.stream_id,
                                CAST((s.observed_at - ?) / ? AS INTEGER)
                            ORDER BY s.observed_at DESC
                        ) AS row_number
                    FROM window_samples ws
                    JOIN snapshots s ON s.id = ws.snapshot_id
                    WHERE s.account_key = ?
                      AND s.observed_at >= ?
                      AND s.observed_at <= ?
                )
                SELECT id, stream_id, observed_at, remaining_percent, used_percent, resets_at
                FROM ranked
                WHERE row_number = 1
                ORDER BY observed_at ASC, stream_id ASC
                """)
            sqlite3_bind_double(statement, 1, since.timeIntervalSince1970)
            sqlite3_bind_double(statement, 2, bucketWidth)
            Self.bind(accountKey, to: 3, in: statement)
            sqlite3_bind_double(statement, 4, since.timeIntervalSince1970)
            sqlite3_bind_double(statement, 5, until.timeIntervalSince1970)
        } else {
            statement = try Self.prepare(db, sql: """
                SELECT
                    ws.id, ws.stream_id, s.observed_at, ws.remaining_percent,
                    ws.used_percent, ws.resets_at
                FROM window_samples ws
                JOIN snapshots s ON s.id = ws.snapshot_id
                WHERE s.account_key = ?
                  AND s.observed_at >= ?
                  AND s.observed_at <= ?
                ORDER BY s.observed_at ASC, ws.stream_id ASC, ws.id ASC
                """)
            Self.bind(accountKey, to: 1, in: statement)
            sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
            sqlite3_bind_double(statement, 3, until.timeIntervalSince1970)
        }
        defer { sqlite3_finalize(statement) }

        var values: [HistoryPoint] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let streamID = Self.text(statement, column: 1) {
                let remaining = sqlite3_column_double(statement, 3)
                let resetsAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
                values.append(HistoryPoint(
                    id: sqlite3_column_int64(statement, 0),
                    streamID: streamID,
                    observedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    remainingPercent: remaining,
                    usedPercent: sqlite3_column_double(statement, 4),
                    resetsAt: resetsAt
                ))
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        return values
    }

    func creditsCoverage(
        accountKey: String,
        since: Date,
        until: Date = Date()
    ) throws -> HistoryCoverage {
        let db = try requireDatabase()
        let statement = try Self.prepare(db, sql: """
            WITH filtered AS (
                SELECT s.id, s.observed_at
                FROM snapshots s
                JOIN credit_samples cs ON cs.snapshot_id = s.id
                WHERE s.account_key = ? AND s.observed_at >= ? AND s.observed_at <= ?
            ), gaps AS (
                SELECT observed_at - LAG(observed_at) OVER (ORDER BY observed_at, id) AS gap
                FROM filtered
            )
            SELECT
                (SELECT COUNT(*) FROM filtered),
                (SELECT MIN(observed_at) FROM filtered),
                (SELECT MAX(observed_at) FROM filtered),
                COALESCE((SELECT MAX(gap) FROM gaps), 0)
            """)
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, until.timeIntervalSince1970)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        let count = Int(sqlite3_column_int64(statement, 0))
        let first = sqlite3_column_type(statement, 1) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
        let last = sqlite3_column_type(statement, 2) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
        return HistoryCoverage(
            snapshotCount: count,
            sampleCount: count,
            firstObservedAt: first,
            lastObservedAt: last,
            maximumGap: sqlite3_column_double(statement, 3)
        )
    }

    func creditsPoints(
        accountKey: String,
        since: Date,
        until: Date = Date(),
        maximumPoints: Int = 1_500
    ) throws -> [CreditsHistoryPoint] {
        let db = try requireDatabase()
        let duration = max(1, until.timeIntervalSince(since))
        let bucketWidth = max(1, duration / Double(max(1, maximumPoints)))
        let statement = try Self.prepare(db, sql: """
            WITH ranked AS (
                SELECT
                    cs.id, cs.snapshot_id, s.observed_at, cs.has_credits, cs.unlimited,
                    cs.balance_text, cs.balance_value,
                    ROW_NUMBER() OVER (
                        PARTITION BY CAST((s.observed_at - ?) / ? AS INTEGER)
                        ORDER BY s.observed_at DESC, cs.id DESC
                    ) AS row_number
                FROM credit_samples cs
                JOIN snapshots s ON s.id = cs.snapshot_id
                WHERE s.account_key = ? AND s.observed_at >= ? AND s.observed_at <= ?
            )
            SELECT id, snapshot_id, observed_at, has_credits, unlimited, balance_text, balance_value
            FROM ranked
            WHERE row_number = 1
            ORDER BY observed_at ASC, id ASC
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 2, bucketWidth)
        Self.bind(accountKey, to: 3, in: statement)
        sqlite3_bind_double(statement, 4, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 5, until.timeIntervalSince1970)
        return try Self.readCreditsPoints(db, statement: statement)
    }

    func rawCreditsSamples(
        accountKey: String,
        since: Date,
        until: Date = Date(),
        before cursor: RawHistoryCursor? = nil,
        limit: Int = 500
    ) throws -> CreditsHistoryPage {
        let db = try requireDatabase()
        let statement = try Self.prepare(db, sql: """
            SELECT
                cs.id, cs.snapshot_id, s.observed_at, cs.has_credits, cs.unlimited,
                cs.balance_text, cs.balance_value
            FROM credit_samples cs
            JOIN snapshots s ON s.id = cs.snapshot_id
            WHERE s.account_key = ?
              AND s.observed_at >= ?
              AND s.observed_at <= ?
              AND (
                    ? IS NULL
                 OR s.observed_at < ?
                 OR (s.observed_at = ? AND cs.id < ?)
              )
            ORDER BY s.observed_at DESC, cs.id DESC
            LIMIT ?
            """)
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, until.timeIntervalSince1970)
        if let cursor {
            sqlite3_bind_double(statement, 4, cursor.observedAt.timeIntervalSince1970)
            sqlite3_bind_double(statement, 5, cursor.observedAt.timeIntervalSince1970)
            sqlite3_bind_double(statement, 6, cursor.observedAt.timeIntervalSince1970)
            sqlite3_bind_int64(statement, 7, cursor.sampleID)
        } else {
            for index in 4...7 { sqlite3_bind_null(statement, Int32(index)) }
        }
        let requestedLimit = max(1, limit)
        sqlite3_bind_int(statement, 8, Int32(min(Int(Int32.max), requestedLimit + 1)))
        var values = try Self.readCreditsPoints(db, statement: statement)
        let hasMore = values.count > requestedLimit
        if hasMore { values.removeLast(values.count - requestedLimit) }
        let nextCursor = hasMore ? values.last.map {
            RawHistoryCursor(observedAt: $0.observedAt, sampleID: $0.id)
        } : nil
        return CreditsHistoryPage(samples: values, nextCursor: nextCursor)
    }

    private static func readCreditsPoints(
        _ db: OpaquePointer,
        statement: OpaquePointer
    ) throws -> [CreditsHistoryPoint] {
        var values: [CreditsHistoryPoint] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            values.append(CreditsHistoryPoint(
                id: sqlite3_column_int64(statement, 0),
                snapshotID: sqlite3_column_int64(statement, 1),
                observedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                hasCredits: sqlite3_column_int(statement, 3) != 0,
                unlimited: sqlite3_column_int(statement, 4) != 0,
                balance: Self.text(statement, column: 5),
                numericBalance: sqlite3_column_type(statement, 6) == SQLITE_NULL
                    ? nil
                    : sqlite3_column_double(statement, 6)
            ))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        return values
    }

    func resetObservations(
        accountKey: String,
        since: Date,
        until: Date = Date()
    ) throws -> [ResetObservation] {
        let db = try requireDatabase()
        let statement = try Self.prepare(db, sql: """
            SELECT
                id, stream_id, interval_start, interval_end, scheduled_at,
                previous_remaining_percent, current_remaining_percent,
                previous_resets_at, current_resets_at, reason
            FROM reset_observations
            WHERE account_key = ? AND interval_end >= ? AND interval_end <= ?
            ORDER BY interval_end DESC, id DESC
            """)
        defer { sqlite3_finalize(statement) }
        Self.bind(accountKey, to: 1, in: statement)
        sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, until.timeIntervalSince1970)
        var values: [ResetObservation] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let streamID = Self.text(statement, column: 1),
               let reasonRaw = Self.text(statement, column: 9),
               let reason = ResetObservationReason(rawValue: reasonRaw) {
                values.append(ResetObservation(
                    id: sqlite3_column_int64(statement, 0),
                    streamID: streamID,
                    intervalStart: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    intervalEnd: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                    scheduledAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                    previousRemainingPercent: sqlite3_column_double(statement, 5),
                    currentRemainingPercent: sqlite3_column_double(statement, 6),
                    previousResetsAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 7)),
                    currentResetsAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)),
                    reason: reason
                ))
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        return values
    }

    func clear(accountKey: String) throws {
        let db = try requireDatabase()
        do {
            let statement = try Self.prepare(db, sql: "DELETE FROM snapshots WHERE account_key = ?")
            defer { sqlite3_finalize(statement) }
            Self.bind(accountKey, to: 1, in: statement)
            try Self.stepDone(db, statement: statement)
        }
        try Self.execute(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        try Self.execute(db, sql: "VACUUM")
    }

    func databaseSizeBytes() -> Int64 {
        let paths = [databaseURL.path, databaseURL.path + "-wal", databaseURL.path + "-shm"]
        return paths.reduce(0) { total, path in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? NSNumber
            else { return total }
            return total + size.int64Value
        }
    }

    private func requireDatabase() throws -> OpaquePointer {
        connection.handle
    }

    private static func configureAndMigrate(_ db: OpaquePointer) throws {
        try execute(db, sql: "PRAGMA journal_mode=WAL")
        try execute(db, sql: "PRAGMA synchronous=NORMAL")
        try execute(db, sql: "PRAGMA foreign_keys=ON")
        let existingVersion = try userVersion(db)
        try execute(db, sql: """
            CREATE TABLE IF NOT EXISTS snapshots(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                account_key TEXT NOT NULL,
                observed_at REAL NOT NULL,
                plan_type TEXT,
                source TEXT NOT NULL
            )
            """)
        try execute(db, sql: """
            CREATE TABLE IF NOT EXISTS window_samples(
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
            )
            """)
        try execute(
            db,
            sql: "CREATE INDEX IF NOT EXISTS snapshots_account_time ON snapshots(account_key, observed_at)"
        )
        try execute(
            db,
            sql: "CREATE INDEX IF NOT EXISTS samples_snapshot_stream ON window_samples(snapshot_id, stream_id)"
        )
        // 写入每个窗口前都要查询该 stream 的最近样本；历史长期积累后依靠此索引
        // 避免在全部 window_samples 上反复扫描。
        try execute(
            db,
            sql: "CREATE INDEX IF NOT EXISTS samples_stream_snapshot ON window_samples(stream_id, snapshot_id DESC)"
        )
        try execute(db, sql: """
            CREATE TABLE IF NOT EXISTS credit_samples(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                snapshot_id INTEGER NOT NULL UNIQUE REFERENCES snapshots(id) ON DELETE CASCADE,
                has_credits INTEGER NOT NULL,
                unlimited INTEGER NOT NULL,
                balance_text TEXT,
                balance_value REAL
            )
            """)
        try execute(
            db,
            sql: "CREATE INDEX IF NOT EXISTS credits_snapshot ON credit_samples(snapshot_id)"
        )
        try execute(db, sql: """
            CREATE TABLE IF NOT EXISTS reset_observations(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                account_key TEXT NOT NULL,
                stream_id TEXT NOT NULL,
                previous_sample_id INTEGER NOT NULL REFERENCES window_samples(id) ON DELETE CASCADE,
                current_sample_id INTEGER NOT NULL UNIQUE REFERENCES window_samples(id) ON DELETE CASCADE,
                interval_start REAL NOT NULL,
                interval_end REAL NOT NULL,
                scheduled_at REAL NOT NULL,
                previous_remaining_percent REAL NOT NULL,
                current_remaining_percent REAL NOT NULL,
                previous_resets_at REAL NOT NULL,
                current_resets_at REAL NOT NULL,
                reason TEXT NOT NULL
            )
            """)
        try execute(
            db,
            sql: "CREATE INDEX IF NOT EXISTS reset_observations_account_time ON reset_observations(account_key, interval_end)"
        )
        // 重置事件回填是对全量 window_samples 的窗口函数扫描，数据量大时成本很高；
        // 只在 schema 版本低于 3 时执行一次，之后靠写入路径逐条检测，
        // 避免每次启动都全表扫描（user_version 只写不读会导致回填反复执行）。
        guard existingVersion < 3 else { return }
        // 首次升级时从未经抽样的原始相邻记录回填。滚动 resetsAt 的小幅平移不会被误判。
        try execute(db, sql: """
            INSERT OR IGNORE INTO reset_observations(
                account_key, stream_id, previous_sample_id, current_sample_id,
                interval_start, interval_end, scheduled_at,
                previous_remaining_percent, current_remaining_percent,
                previous_resets_at, current_resets_at, reason
            )
            WITH ordered AS (
                SELECT
                    s.account_key, ws.stream_id, ws.id AS current_sample_id,
                    s.observed_at AS interval_end,
                    ws.remaining_percent AS current_remaining,
                    ws.resets_at AS current_resets,
                    ws.window_minutes,
                    LAG(ws.id) OVER (
                        PARTITION BY s.account_key, ws.stream_id ORDER BY s.observed_at, ws.id
                    ) AS previous_sample_id,
                    LAG(s.observed_at) OVER (
                        PARTITION BY s.account_key, ws.stream_id ORDER BY s.observed_at, ws.id
                    ) AS interval_start,
                    LAG(ws.remaining_percent) OVER (
                        PARTITION BY s.account_key, ws.stream_id ORDER BY s.observed_at, ws.id
                    ) AS previous_remaining,
                    LAG(ws.resets_at) OVER (
                        PARTITION BY s.account_key, ws.stream_id ORDER BY s.observed_at, ws.id
                    ) AS previous_resets
                FROM window_samples ws
                JOIN snapshots s ON s.id = ws.snapshot_id
            )
            SELECT
                account_key, stream_id, previous_sample_id, current_sample_id,
                interval_start, interval_end, previous_resets,
                previous_remaining, current_remaining,
                previous_resets, current_resets,
                CASE
                    WHEN current_remaining > previous_remaining + 0.01
                     AND current_resets - previous_resets >= MAX(60.0, window_minutes * 30.0)
                     AND ABS(
                        (current_resets - previous_resets) - (interval_end - interval_start)
                     ) > MAX(5.0, (interval_end - interval_start) * 0.05)
                        THEN 'both'
                    WHEN current_remaining > previous_remaining + 0.01
                        THEN 'quota_increased'
                    ELSE 'schedule_rolled'
                END
            FROM ordered
            WHERE previous_sample_id IS NOT NULL
              AND (
                    current_remaining > previous_remaining + 0.01
                 OR (
                        current_resets - previous_resets >= MAX(60.0, window_minutes * 30.0)
                    AND ABS(
                        (current_resets - previous_resets) - (interval_end - interval_start)
                    ) > MAX(5.0, (interval_end - interval_start) * 0.05)
                 )
              )
            """)
        try execute(db, sql: "PRAGMA user_version=3")
    }

    private static func latestSample(
        _ db: OpaquePointer,
        accountKey: String,
        streamID: String
    ) throws -> StoredSample? {
        let statement = try prepare(db, sql: """
            SELECT ws.id, s.observed_at, ws.remaining_percent, ws.resets_at
            FROM window_samples ws
            JOIN snapshots s ON s.id = ws.snapshot_id
            WHERE s.account_key = ? AND ws.stream_id = ?
            ORDER BY s.observed_at DESC, ws.id DESC
            LIMIT 1
            """)
        defer { sqlite3_finalize(statement) }
        bind(accountKey, to: 1, in: statement)
        bind(streamID, to: 2, in: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else {
            if result == SQLITE_DONE { return nil }
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
        return StoredSample(
            id: sqlite3_column_int64(statement, 0),
            observedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
            remainingPercent: sqlite3_column_double(statement, 2),
            resetsAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
        )
    }

    private static func insertResetObservation(
        _ db: OpaquePointer,
        accountKey: String,
        streamID: String,
        previous: StoredSample,
        currentSampleID: Int64,
        currentObservedAt: Date,
        currentRemaining: Double,
        currentResetsAt: Date,
        reason: ResetObservationReason
    ) throws {
        let statement = try prepare(db, sql: """
            INSERT OR IGNORE INTO reset_observations(
                account_key, stream_id, previous_sample_id, current_sample_id,
                interval_start, interval_end, scheduled_at,
                previous_remaining_percent, current_remaining_percent,
                previous_resets_at, current_resets_at, reason
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(statement) }
        bind(accountKey, to: 1, in: statement)
        bind(streamID, to: 2, in: statement)
        sqlite3_bind_int64(statement, 3, previous.id)
        sqlite3_bind_int64(statement, 4, currentSampleID)
        sqlite3_bind_double(statement, 5, previous.observedAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 6, currentObservedAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 7, previous.resetsAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 8, previous.remainingPercent)
        sqlite3_bind_double(statement, 9, currentRemaining)
        sqlite3_bind_double(statement, 10, previous.resetsAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 11, currentResetsAt.timeIntervalSince1970)
        bind(reason.rawValue, to: 12, in: statement)
        try stepDone(db, statement: statement)
    }

    private static func execute(_ db: OpaquePointer, sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) }
                ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errorPointer)
            throw QuotaHistoryError.execute(message)
        }
    }

    private static func prepare(_ db: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw QuotaHistoryError.prepare(String(cString: sqlite3_errmsg(db)))
        }
        return statement
    }

    private static func stepDone(_ db: OpaquePointer, statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw QuotaHistoryError.execute(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func bind(_ value: String?, to index: Int32, in statement: OpaquePointer) {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    private static func text(_ statement: OpaquePointer, column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, column)
        else { return nil }
        return String(cString: pointer)
    }
}
