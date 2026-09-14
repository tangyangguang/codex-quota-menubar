import Foundation

// MARK: - Tibo 重置动态（AIHOT 开放 API）

// 数据来源：GET https://aihot.news/api/v1/codex-resets
// 匿名只读、无需 API Key，聚合 Tibo（@thsottiaux）在 X 上发布的
// Codex 全员重置与重置卡发放消息，时区固定为 Asia/Shanghai。
// 该接口是第三方（AIHOT）维护的信息聚合，不是 OpenAI 官方接口；
// 响应头声明商业使用需书面授权，本应用仅在个人本地只读展示并附原帖链接。

/// 重置动态接口的完整响应（schemaVersion == 1）。
struct ResetFeedResponse: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let timezone: String?
    /// AIHOT 服务端最后检查时间。
    let checkedAt: Date?
    let historyFrom: Date?
    let count: Int?
    let events: [ResetEvent]

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        // 接口时间均带显式时区偏移（如 2026-09-12T16:09:17.000+08:00）。
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = ISO8601DateParsing.parse(raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "无法解析日期：\(raw)"
                )
            }
            return date
        }
        return decoder
    }
}

/// 单条重置相关事件。
struct ResetEvent: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let type: ResetEventType
    /// 接口自带中文分类标签（"全员重置"/"发重置卡"）。
    let label: String?
    let status: ResetEventStatus
    let title: String
    /// 适用范围（如 "Plus、Pro、Business"、"所有付费订阅"）；接口可能返回空字符串。
    let scope: String?
    let createdAt: Date?
    let updatedAt: Date?
    /// 已确认事件的确认时间；预告事件为 null。
    let confirmedAt: Date?
    /// 接口给出的发生日期（yyyy-MM-dd），可能为 null。
    let occurredOn: String?
    let confirmationBasis: String?
    let schedule: ResetSchedule?
    let posts: [ResetPost]
    let url: URL?

    /// scope 空字符串统一视为"未说明适用范围"。
    var scopeText: String? {
        guard let scope, !scope.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return scope
    }

    /// 用于排序与"最近发生"判断的事件时间：
    /// 已确认 → 确认时间；预告 → 计划窗口起点；都没有 → 帖子发布时间 / 记录创建时间。
    var sortDate: Date? {
        confirmedAt
            ?? schedule?.from
            ?? posts.compactMap(\.publishedAt).max()
            ?? createdAt
    }
}

enum ResetEventType: String, Codable, Sendable, Equatable {
    /// 全员用量直接重置。
    case directReset = "direct_reset"
    /// 发放重置卡（banked reset）。
    case resetCredit = "reset_credit"
    /// 前向兼容：服务端新增类型时不致解码失败。
    case other

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ResetEventType(rawValue: raw) ?? .other
    }

    var iconName: String {
        switch self {
        case .directReset: return "bolt.fill"
        case .resetCredit: return "ticket.fill"
        case .other: return "circle.hexagongrid.fill"
        }
    }
}

enum ResetEventStatus: String, Codable, Sendable, Equatable {
    /// 仅预告，尚未确认发生。
    case announced
    /// 已确认完成/已发放。
    case confirmed
    case other

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ResetEventStatus(rawValue: raw) ?? .other
    }
}

struct ResetSchedule: Codable, Sendable, Equatable {
    let precision: SchedulePrecision
    let from: Date?
    let through: Date?
    /// 接口预格式化的北京时间说明，如"北京时间预计 9月12日 15:00 前"。
    let label: String?
}

enum SchedulePrecision: String, Codable, Sendable, Equatable {
    case approximate
    case deadline
    case window
    case date
    case other

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = SchedulePrecision(rawValue: raw) ?? .other
    }
}

struct ResetPost: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let publishedAt: Date?
    /// 接口归类的发帖阶段（"预告"/"确认完成"/"发卡预告"/"确认发卡"）。
    let stage: String?
    /// 中文译文摘要。
    let text: String?
    /// 英文原文。
    let originalText: String?
    let url: URL?
}

// MARK: - 派生展示逻辑

extension ResetFeedResponse {
    /// 尚在未来的预告事件（计划窗口结束时间仍晚于 now），按计划时间升序。
    /// 预告可能只给起点（deadline/approximate），此时用起点判断。
    func upcomingEvents(now: Date = Date()) -> [ResetEvent] {
        events
            .filter { $0.status == .announced }
            .filter { event in
                guard let edge = event.schedule?.through ?? event.schedule?.from else { return false }
                return edge > now
            }
            .sorted { lhs, rhs in
                let l = lhs.schedule?.from ?? lhs.schedule?.through ?? .distantFuture
                let r = rhs.schedule?.from ?? rhs.schedule?.through ?? .distantFuture
                return l < r
            }
    }

    /// 预告时间窗已过、但服务端尚未标记 confirmed 的事件（Tibo 预告后未必更新状态，
    /// 历史上大量预告一直保持 announced）。
    /// - Parameter withinHours: 仅返回窗口结束时间距今不超过该小时数的事件；
    ///   nil 表示不限（列表展示用）。头部“待确认”告警应传较短窗口，避免陈年旧预告常年报警。
    func overdueAnnouncedEvents(now: Date = Date(), withinHours: Int? = nil) -> [ResetEvent] {
        events
            .filter { $0.status == .announced }
            .compactMap { event -> (ResetEvent, Date)? in
                guard let edge = event.schedule?.through ?? event.schedule?.from else { return nil }
                return (event, edge)
            }
            .filter { _, edge in
                edge <= now
                && (withinHours.map { now.timeIntervalSince(edge) <= Double($0) * 3_600 } ?? true)
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }

    /// 已确认事件，按确认时间降序。
    func confirmedEvents(now: Date = Date()) -> [ResetEvent] {
        events
            .filter { $0.status == .confirmed }
            .sorted { ($0.confirmedAt ?? $0.sortDate ?? .distantPast) >
                      ($1.confirmedAt ?? $1.sortDate ?? .distantPast) }
    }

    /// 最近动态流：全部事件（含过期未确认的预告）按事件时间降序。
    /// 仍在未来的预告已在卡片顶部单独高亮，调用方可自行过滤避免重复。
    func recentEvents(limit: Int, now: Date = Date()) -> [ResetEvent] {
        events
            .sorted { ($0.sortDate ?? .distantPast) > ($1.sortDate ?? .distantPast) }
            .prefix(limit)
            .map { $0 }
    }

    struct FeedStats: Equatable, Sendable {
        var directResets: Int = 0
        var resetCredits: Int = 0
    }

    /// 最近 days 天内**已确认**事件的次数统计（预告不计，避免虚惊）。
    func stats(within days: Int, now: Date = Date()) -> FeedStats {
        let cutoff = now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
        var result = FeedStats()
        for event in events where event.status == .confirmed {
            guard let date = event.confirmedAt ?? event.sortDate, date >= cutoff else { continue }
            switch event.type {
            case .directReset: result.directResets += 1
            case .resetCredit: result.resetCredits += 1
            case .other: break
            }
        }
        return result
    }
}

extension ResetEvent {
    /// 列表/卡片主时间：确认时间 → 计划时间 → 最近帖子时间 → 记录时间。
    var displayDate: Date? {
        confirmedAt ?? schedule?.from ?? sortDate
    }

    /// 该事件最新的一条帖子（按发布时间）。
    var latestPost: ResetPost? {
        posts.max { ($0.publishedAt ?? .distantPast) < ($1.publishedAt ?? .distantPast) }
    }

    /// 预告高亮卡的标题。
    var upcomingHeadline: String {
        switch type {
        case .directReset: return "下一次全员重置"
        case .resetCredit: return "重置卡即将发放"
        case .other: return "下一次重置相关动态"
        }
    }

    /// 面向当前时刻的倒计时短语（如“约 2 小时后开始”）；
    /// 非预告、无计划时间或时间窗已过时返回 nil——过期预告由 UI 标“待确认”。
    func countdownText(now: Date = Date()) -> String? {
        guard let schedule else { return nil }
        if let from = schedule.from, let through = schedule.through,
           from != through, now >= from, now <= through {
            return "预计时间窗口进行中"
        }
        let target = schedule.from ?? schedule.through
        guard let target, target > now else { return nil }
        let duration = Self.compactDuration(target.timeIntervalSince(now))
        switch schedule.precision {
        case .deadline: return "\(duration)内截止"
        case .window: return "约 \(duration)后开始"
        case .approximate: return "约 \(duration)后"
        case .date, .other: return "\(duration)后"
        }
    }

    /// “12 分钟” / “2 小时 5 分” / “3 天 2 小时”。
    static func compactDuration(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(interval / 60))
        if minutes < 60 { return "\(minutes) 分钟" }
        if minutes < 24 * 60 {
            let hours = minutes / 60
            let remainder = minutes % 60
            return remainder == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainder) 分"
        }
        let days = minutes / (24 * 60)
        let hours = (minutes % (24 * 60)) / 60
        return hours == 0 ? "\(days) 天" : "\(days) 天 \(hours) 小时"
    }
}

// MARK: - 网络拉取

enum ResetFeedError: LocalizedError {
    case invalidResponse
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "重置动态响应无法解析"
        case .httpStatus(let code): return "重置动态请求失败（HTTP \(code)）"
        }
    }
}

protocol ResetFeedProviding: Sendable {
    /// 拉取动态。
    /// - Parameter etag: 上次响应的 ETag；服务端未变化时返回 `.notModified`。
    func fetch(etag: String?) async throws -> ResetFeedFetchResult
}

enum ResetFeedFetchResult: Sendable, Equatable {
    case updated(ResetFeedResponse, etag: String?)
    case notModified
}

struct ResetFeedProvider: ResetFeedProviding {
    static let endpoint = URL(string: "https://aihot.news/api/v1/codex-resets")!
    /// 重置日历页面（人工浏览完整记录与译文）。
    static let calendarURL = URL(string: "https://aihot.news/codex-reset")!

    private let session: URLSession

    init(session: URLSession = ResetFeedProvider.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: config)
    }

    func fetch(etag: String?) async throws -> ResetFeedFetchResult {
        var request = URLRequest(url: Self.endpoint)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        guard let http = response as? HTTPURLResponse else { throw ResetFeedError.invalidResponse }
        if http.statusCode == 304 { return .notModified }
        guard (200..<300).contains(http.statusCode) else {
            throw ResetFeedError.httpStatus(http.statusCode)
        }
        let feed = try ResetFeedResponse.makeDecoder().decode(ResetFeedResponse.self, from: data)
        let nextETag = http.value(forHTTPHeaderField: "ETag")
        return .updated(feed, etag: nextETag)
    }
}

/// ISO 8601（含/不含毫秒、含时区偏移）解析。
/// 仅在网络响应解码时使用（低频），用局部 formatter 避免 Swift 6 全局并发告警。
enum ISO8601DateParsing {
    static func parse(_ raw: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: raw) { return date }
        let withoutFractional = ISO8601DateFormatter()
        withoutFractional.formatOptions = [.withInternetDateTime]
        return withoutFractional.date(from: raw)
    }
}
