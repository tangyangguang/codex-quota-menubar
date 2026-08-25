import Foundation

/// 解析 Codex app-server / 本地会话日志的 quota 响应。
/// 主要做两件事：
/// 1. 把响应里的所有窗口（primary / secondary / rateLimitsByLimitId 桶）解析成 [RateWindow]，
///    按 `windowMinutes` 长度降序排好，便于按用户偏好挑选。
/// 2. 把窗口按长度分类成 short / weekly / monthly / other。
enum QuotaParser {
    // MARK: - 顶层响应解析

    static func appServerSnapshot(
        from data: Data,
        observedAt: Date = Date(),
        installation: CodexInstallation? = nil
    ) throws -> QuotaSnapshot {
        let root = try jsonObject(data)
        if let error = root["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "未知错误"
            throw QuotaError.appServer(message)
        }

        guard
            let result = root["result"] as? [String: Any]
        else {
            throw QuotaError.noUsableWindow
        }

        let (windows, additionalBucketCount) = parseAllWindows(
            rateLimits: result["rateLimits"] as? [String: Any],
            rateLimitsByLimitId: result["rateLimitsByLimitId"] as? [String: Any]
        )
        let resetCredits = parseResetCredits(result["rateLimitResetCredits"] as? [String: Any])

        guard !windows.isEmpty else {
            throw QuotaError.noUsableWindow
        }

        return QuotaSnapshot(
            windows: windows,
            additionalBucketCount: additionalBucketCount,
            resetCredits: resetCredits,
            observedAt: observedAt,
            source: .appServer,
            installation: installation
        )
    }

    static func accountInfo(from data: Data) -> CodexAccountInfo? {
        guard
            let root = try? jsonObject(data),
            root["error"] == nil
        else {
            return nil
        }
        // 兼容两种形态：result.account（v1） 或 直接顶层 account（少数 schema）。
        let account: [String: Any]?
        if let result = root["result"] as? [String: Any],
           let value = result["account"] as? [String: Any] {
            account = value
        } else if let value = root["account"] as? [String: Any] {
            account = value
        } else {
            account = nil
        }

        let requiresOpenaiAuth: Bool = {
            if let result = root["result"] as? [String: Any],
               let value = result["requiresOpenaiAuth"] as? Bool {
                return value
            }
            if let value = root["requiresOpenaiAuth"] as? Bool {
                return value
            }
            return false
        }()

        guard let account else {
            // 没有 account 字段也允许（极少数 schema）：返回最小可用信息。
            return CodexAccountInfo(
                email: nil,
                planType: nil,
                accountType: nil,
                credentialSource: nil,
                requiresOpenaiAuth: requiresOpenaiAuth
            )
        }
        return CodexAccountInfo(
            email: account["email"] as? String,
            planType: account["planType"] as? String,
            accountType: account["type"] as? String,
            credentialSource: account["credentialSource"] as? String,
            requiresOpenaiAuth: requiresOpenaiAuth
        )
    }

    static func logSnapshot(from data: Data) -> QuotaSnapshot? {
        guard
            let root = try? jsonObject(data),
            let payload = root["payload"] as? [String: Any],
            let limits = payload["rate_limits"] as? [String: Any]
        else {
            return nil
        }

        let (windows, _) = parseAllWindows(
            rateLimits: limits,
            rateLimitsByLimitId: nil
        )
        guard !windows.isEmpty else { return nil }

        let observedAt: Date
        if let timestamp = root["timestamp"] as? String,
           let date = parseISO8601(timestamp) {
            observedAt = date
        } else if let first = windows.first {
            // 没有 timestamp 时用"重置时刻 - 窗口长度"作为观测时间的近似。
            observedAt = first.resetsAt.addingTimeInterval(-first.windowMinutes * 60)
        } else {
            observedAt = Date()
        }

        return QuotaSnapshot(
            windows: windows,
            additionalBucketCount: 0,
            resetCredits: nil,
            observedAt: observedAt,
            source: .sessionLog
        )
    }

    // MARK: - 窗口解析

    /// 把 primary / secondary / rateLimitsByLimitId 桶合并成一个数组，按 windowMinutes 降序。
    /// 返回的元组第二个值是"额外桶数量"（不含 primary/secondary），用于 UI 提示。
    private static func parseAllWindows(
        rateLimits: [String: Any]?,
        rateLimitsByLimitId: [String: Any]?
    ) -> ([RateWindow], Int) {
        var windows: [RateWindow] = []
        if let rateLimits {
            if let primary = rateLimits["primary"] as? [String: Any],
               let window = parseWindow(primary, camelCase: true, origin: "primary", limitName: nil) {
                windows.append(window)
            }
            if let secondary = rateLimits["secondary"] as? [String: Any],
               let window = parseWindow(secondary, camelCase: true, origin: "secondary", limitName: nil) {
                windows.append(window)
            }
        }
        var additional = 0
        if let byId = rateLimitsByLimitId {
            for (limitId, value) in byId {
                guard let dict = value as? [String: Any] else { continue }
                let limitName = dict["limitName"] as? String
                if let primary = dict["primary"] as? [String: Any],
                   let window = parseWindow(primary, camelCase: true, origin: "limit:\(limitId)", limitName: limitName) {
                    windows.append(window)
                    additional += 1
                }
                if let secondary = dict["secondary"] as? [String: Any],
                   let window = parseWindow(secondary, camelCase: true, origin: "limit:\(limitId)", limitName: limitName) {
                    windows.append(window)
                    additional += 1
                }
            }
        }
        windows.sort { $0.windowMinutes > $1.windowMinutes }
        return (windows, additional)
    }

    private static func parseWindow(
        _ value: [String: Any]?,
        camelCase: Bool,
        origin: String,
        limitName: String?
    ) -> RateWindow? {
        guard let value else { return nil }
        // 同时支持 camelCase (app-server) 和 snake_case (本地日志) 两种字段名。
        let used = number(camelCase ? value["usedPercent"] : value["used_percent"])
            ?? number(value["usedPercent"])
            ?? number(value["used_percent"])
        let duration = number(camelCase ? value["windowDurationMins"] : value["window_minutes"])
            ?? number(value["windowDurationMins"])
            ?? number(value["window_minutes"])
        let reset = number(camelCase ? value["resetsAt"] : value["resets_at"])
            ?? number(value["resetsAt"])
            ?? number(value["resets_at"])
        guard
            let used, let duration, let reset,
            used.isFinite, duration > 0, reset > 0
        else {
            return nil
        }
        let serverLabel = (value["limitName"] as? String) ?? limitName
        return RateWindow(
            usedPercent: used,
            windowMinutes: duration,
            resetsAt: Date(timeIntervalSince1970: reset),
            kind: classify(windowMinutes: duration),
            label: serverLabel,
            origin: origin
        )
    }

    private static func parseResetCredits(_ value: [String: Any]?) -> ResetCreditInfo? {
        guard let value else { return nil }
        // schema 里两种命名都出现过，优先驼峰。
        let count: Int? = {
            if let n = value["availableCount"] as? NSNumber { return n.intValue }
            if let n = value["available_count"] as? NSNumber { return n.intValue }
            if let s = value["availableCount"] as? String { return Int(s) }
            if let s = value["available_count"] as? String { return Int(s) }
            return nil
        }()
        guard let count else { return nil }

        // 详情数组里可能含 title / reset 信息；只取第一个用作"下一个 credit 提示"。
        var nextTitle: String?
        var nextReset: Date?
        if let details = value["credits"] as? [[String: Any]] ?? value["details"] as? [[String: Any]] {
            for detail in details {
                if nextTitle == nil {
                    nextTitle = (detail["title"] as? String) ?? (detail["name"] as? String)
                }
                if nextReset == nil {
                    if let ts = detail["resetsAt"] as? NSNumber {
                        nextReset = Date(timeIntervalSince1970: ts.doubleValue)
                    } else if let ts = detail["reset_at"] as? NSNumber {
                        nextReset = Date(timeIntervalSince1970: ts.doubleValue)
                    } else if let s = detail["resetsAt"] as? String, let d = parseISO8601(s) {
                        nextReset = d
                    }
                }
                if nextTitle != nil && nextReset != nil { break }
            }
        }
        return ResetCreditInfo(
            availableCount: count,
            nextCreditTitle: nextTitle,
            nextCreditResetAt: nextReset
        )
    }

    // MARK: - 工具

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QuotaError.appServer("响应格式无效")
        }
        return object
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    // Codex 历史日志里两种合法格式都出现过：有小数秒和无小数秒。
    nonisolated(unsafe) private static let iso8601Formatters: [ISO8601DateFormatter] = {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeSeconds = ISO8601DateFormatter()
        wholeSeconds.formatOptions = [.withInternetDateTime]
        return [fractional, wholeSeconds]
    }()

    private static func parseISO8601(_ value: String) -> Date? {
        iso8601Formatters.lazy.compactMap { $0.date(from: value) }.first
    }

    /// 按窗口长度分类。
    /// - 短窗口：< 1.5 天（典型 5h = 300 分钟）
    /// - 周：6 – 8 天
    /// - 月：28 – 32 天
    /// - 其他：兜底
    static func classify(windowMinutes: Double) -> RateWindowKind {
        let oneAndHalfDays = 1.5 * 24 * 60
        let weekStart = 6.0 * 24 * 60
        let weekEnd = 8.0 * 24 * 60
        let monthStart = 28.0 * 24 * 60
        let monthEnd = 32.0 * 24 * 60
        if windowMinutes < oneAndHalfDays { return .short }
        if windowMinutes >= weekStart && windowMinutes <= weekEnd { return .weekly }
        if windowMinutes >= monthStart && windowMinutes <= monthEnd { return .monthly }
        return .other
    }
}
