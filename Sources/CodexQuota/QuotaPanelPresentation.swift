import Foundation

/// 仅负责面板文案；不把缺失数据解释为零，也不推断 Credits 币种或券的有效期。
enum QuotaPanelPresentation {
    static func creditsText(_ credits: CreditsInfo?) -> String {
        guard let credits else { return "未返回 Credits 信息" }
        if credits.unlimited { return "Unlimited" }
        if let balance = credits.numericBalance {
            return "\(QuotaSnapshot.format(percent: balance)) Credits"
        }
        return credits.hasCredits ? "可用 · 未返回数值" : "不可用 · 未返回数值"
    }

    static func resetText(until date: Date, now: Date = Date()) -> String {
        guard date > now else { return "已到计划重置时间 · 等待更新" }
        let seconds = Int(date.timeIntervalSince(now))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        let remaining: String
        if days > 0 {
            remaining = hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天"
        } else if hours > 0 {
            remaining = minutes > 0 ? "\(hours) 小时 \(minutes) 分" : "\(hours) 小时"
        } else {
            remaining = minutes > 0 ? "\(minutes) 分钟" : "不到 1 分钟"
        }
        return "\(remaining)后重置"
    }

    static func planActiveUntilText(
        _ subscription: PlanSubscription,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        let digits = min(9, max(0, subscription.fractionalSecondDigits))
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss" + (digits > 0 ? "." + String(repeating: "S", count: digits) : "")
        return formatter.string(from: subscription.activeUntil)
    }

    static func planCountdownText(until date: Date, now: Date = Date()) -> String {
        guard date > now else { return "已到本期有效截止时间" }
        let totalSeconds = max(1, Int(ceil(date.timeIntervalSince(now))))
        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        if days > 0 {
            return String(format: "还剩 %d 天 %02d:%02d:%02d", days, hours, minutes, seconds)
        }
        return String(format: "还剩 %02d:%02d:%02d", hours, minutes, seconds)
    }

    static func resetCreditCoverageText(_ credits: ResetCreditInfo) -> String? {
        guard credits.credits.count < credits.availableCount else { return nil }
        if credits.credits.isEmpty { return "服务未返回券详情" }
        return "仅返回 \(credits.credits.count) 张券详情，可用总数以服务端为准。"
    }
}
