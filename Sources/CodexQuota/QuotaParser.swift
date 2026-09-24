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
        let credits = parseAccountCredits(
            rateLimits: result["rateLimits"] as? [String: Any],
            rateLimitsByLimitId: result["rateLimitsByLimitId"] as? [String: Any]
        )

        guard !windows.isEmpty else {
            throw QuotaError.noUsableWindow
        }

        return QuotaSnapshot(
            windows: windows,
            additionalBucketCount: additionalBucketCount,
            resetCredits: resetCredits,
            credits: credits,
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
                chatgptAccountID: nil,
                credentialSource: nil,
                requiresOpenaiAuth: requiresOpenaiAuth
            )
        }
        let workspaceRouting = (root["result"] as? [String: Any])?["workspaceRouting"] as? [String: Any]
            ?? root["workspaceRouting"] as? [String: Any]
        return CodexAccountInfo(
            email: account["email"] as? String,
            planType: account["planType"] as? String,
            accountType: account["type"] as? String,
            chatgptAccountID: workspaceRouting?["chatgptAccountId"] as? String,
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
            credits: parseCredits(limits["credits"] as? [String: Any]),
            observedAt: observedAt,
            source: .sessionLog
        )
    }

    // MARK: - 窗口解析

    /// `rateLimits` 是兼容单桶视图，可能完整镜像 `rateLimitsByLimitId` 中的一个桶。
    /// 多桶视图只要能解析出窗口，就以它为唯一来源；否则才回退到兼容视图，避免重复曲线。
    private static func parseAllWindows(
        rateLimits: [String: Any]?,
        rateLimitsByLimitId: [String: Any]?
    ) -> ([RateWindow], Int) {
        var bucketWindows: [RateWindow] = []
        var bucketCount = 0
        if let byID = rateLimitsByLimitId {
            for (limitID, value) in byID.sorted(by: { $0.key < $1.key }) {
                guard let bucket = value as? [String: Any] else { continue }
                let limitName = bucket["limitName"] as? String
                var parsed: [RateWindow] = []
                if let primary = bucket["primary"] as? [String: Any],
                   let window = parseWindow(
                    primary,
                    camelCase: true,
                    limitID: limitID,
                    role: .primary,
                    limitName: limitName
                   ) {
                    parsed.append(window)
                }
                if let secondary = bucket["secondary"] as? [String: Any],
                   let window = parseWindow(
                    secondary,
                    camelCase: true,
                    limitID: limitID,
                    role: .secondary,
                    limitName: limitName
                   ) {
                    parsed.append(window)
                }
                if !parsed.isEmpty {
                    bucketCount += 1
                    bucketWindows.append(contentsOf: parsed)
                }
            }
        }
        if !bucketWindows.isEmpty {
            bucketWindows.sort(by: windowSort)
            return (bucketWindows, bucketCount)
        }

        var legacyWindows: [RateWindow] = []
        if let rateLimits {
            if let primary = rateLimits["primary"] as? [String: Any],
               let window = parseWindow(
                primary,
                camelCase: true,
                limitID: nil,
                role: .primary,
                limitName: rateLimits["limitName"] as? String
               ) {
                legacyWindows.append(window)
            }
            if let secondary = rateLimits["secondary"] as? [String: Any],
               let window = parseWindow(
                secondary,
                camelCase: true,
                limitID: nil,
                role: .secondary,
                limitName: rateLimits["limitName"] as? String
               ) {
                legacyWindows.append(window)
            }
        }
        legacyWindows.sort(by: windowSort)
        return (legacyWindows, 0)
    }

    private static func windowSort(_ lhs: RateWindow, _ rhs: RateWindow) -> Bool {
        if lhs.windowMinutes != rhs.windowMinutes {
            return lhs.windowMinutes > rhs.windowMinutes
        }
        if lhs.limitID != rhs.limitID {
            return (lhs.limitID ?? "") < (rhs.limitID ?? "")
        }
        return lhs.role.rawValue < rhs.role.rawValue
    }

    private static func parseWindow(
        _ value: [String: Any]?,
        camelCase: Bool,
        limitID: String?,
        role: RateWindowRole,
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
            limitID: limitID,
            label: serverLabel,
            role: role
        )
    }

    /// 兼容视图是官方的单桶快照，优先使用其中的账号级 Credits；旧版本缺失时再查多桶视图。
    private static func parseAccountCredits(
        rateLimits: [String: Any]?,
        rateLimitsByLimitId: [String: Any]?
    ) -> CreditsInfo? {
        if let credits = parseCredits(rateLimits?["credits"] as? [String: Any]) {
            return credits
        }
        guard let rateLimitsByLimitId else { return nil }
        for key in rateLimitsByLimitId.keys.sorted() {
            guard let bucket = rateLimitsByLimitId[key] as? [String: Any],
                  let credits = parseCredits(bucket["credits"] as? [String: Any])
            else { continue }
            return credits
        }
        return nil
    }

    private static func parseCredits(_ value: [String: Any]?) -> CreditsInfo? {
        guard let value else { return nil }
        let hasCredits = (value["hasCredits"] as? Bool) ?? (value["has_credits"] as? Bool)
        guard let hasCredits, let unlimited = value["unlimited"] as? Bool else { return nil }
        let balance: String? = {
            if let text = value["balance"] as? String { return text }
            if let number = value["balance"] as? NSNumber { return number.stringValue }
            return nil
        }()
        return CreditsInfo(hasCredits: hasCredits, unlimited: unlimited, balance: balance)
    }

    private static func parseResetCredits(_ value: [String: Any]?) -> ResetCreditInfo? {
        guard let value else { return nil }
        let count: Int? = {
            if let n = value["availableCount"] as? NSNumber { return n.intValue }
            if let s = value["availableCount"] as? String { return Int(s) }
            return nil
        }()
        guard let count else { return nil }

        let credits: [ResetCreditDetail] = (value["credits"] as? [[String: Any]] ?? []).compactMap { detail in
            guard
                let id = detail["id"] as? String,
                let resetType = detail["resetType"] as? String,
                let status = detail["status"] as? String,
                let grantedTimestamp = number(detail["grantedAt"]),
                grantedTimestamp > 0
            else { return nil }
            let expiresTimestamp = number(detail["expiresAt"])
            return ResetCreditDetail(
                id: id,
                resetType: resetType,
                status: status,
                title: detail["title"] as? String,
                description: detail["description"] as? String,
                grantedAt: Date(timeIntervalSince1970: grantedTimestamp),
                expiresAt: expiresTimestamp.map(Date.init(timeIntervalSince1970:))
            )
        }
        return ResetCreditInfo(availableCount: count, credits: credits)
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
