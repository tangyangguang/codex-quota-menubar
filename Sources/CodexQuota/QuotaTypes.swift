import AppKit
import Foundation

struct CodexInstallation: Identifiable, Equatable, Sendable {
    let path: String
    let displayName: String
    var accountEmail: String?
    var planType: String?
    var accountType: String? = nil
    /// ChatGPT 内部账号 ID；用于把套餐信息严格绑定到当前额度账号。
    var chatgptAccountID: String? = nil
    /// Amazon Bedrock 账号的凭证来源；仅在 accountType == "amazonBedrock" 时有意义。
    var credentialSource: String? = nil
    /// 服务端标记该账号是否需要重新走 OpenAI 认证。
    var requiresOpenaiAuth: Bool = false
    var inspectionFailed = false

    var id: String { path }

    var accountLabel: String {
        if let accountEmail, !accountEmail.isEmpty {
            if let planType, !planType.isEmpty {
                return "\(accountEmail) · \(Self.displayName(forPlan: planType))"
            }
            return accountEmail
        }
        if accountType == "apiKey" { return "API Key" }
        if accountType == "amazonBedrock" { return "Amazon Bedrock" }
        return inspectionFailed ? "不可用或未登录" : "账号信息待读取"
    }

    /// 设置页下拉框用的账号标签；maskingEmail 为 true 时用掩码替代邮箱，保留套餐。
    func accountLabel(maskingEmail: Bool) -> String {
        guard maskingEmail, let accountEmail, !accountEmail.isEmpty else {
            return accountLabel
        }
        if let planType, !planType.isEmpty {
            return "•••••• · \(Self.displayName(forPlan: planType))"
        }
        return "••••••"
    }

    static func displayName(forPlan plan: String) -> String {
        switch plan {
        case "free": return "Free"
        case "go": return "Go"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business", "self_serve_business_usage_based": return "Business"
        case "self_serve_business_prolite": return "Business Pro Lite"
        case "enterprise", "enterprise_cbp_usage_based", "enterprise_cbp_automation", "ent26":
            return "Enterprise"
        case "edu": return "Edu"
        case "edu_plus": return "Edu Plus"
        case "edu_pro": return "Edu Pro"
        case "unknown": return "未识别"
        default: return plan
        }
    }
}

/// 服务的登录方式，对应 app-server 返回的 `account.type`。
enum AccountProvider: String, Sendable, Equatable {
    case chatgpt
    case apiKey
    case amazonBedrock
    case unknown

    init(raw: String?) {
        switch raw {
        case "chatgpt": self = .chatgpt
        case "apiKey": self = .apiKey
        case "amazonBedrock": self = .amazonBedrock
        default: self = .unknown
        }
    }

    var displayName: String {
        switch self {
        case .chatgpt: return "ChatGPT 账号"
        case .apiKey: return "API Key"
        case .amazonBedrock: return "Amazon Bedrock"
        case .unknown: return "未知来源"
        }
    }
}

struct CodexAccountInfo: Equatable, Sendable {
    let email: String?
    let planType: String?
    let accountType: String?
    let chatgptAccountID: String?
    let credentialSource: String?
    let requiresOpenaiAuth: Bool
}

/// 一个用量窗口的分类。
/// 边界值参考 Codex 官方 TUI 与 CodexBar 的实际观测：
/// - 5 小时窗口约 300 分钟
/// - 周窗口约 10,080 分钟
/// - 月窗口约 43,200 分钟
/// primary/secondary 字段位置不可靠，必须按 windowMinutes 数值判断。
enum RateWindowKind: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case short   // < 1.5 天（5h 之类）
    case weekly  // 6 – 8 天
    case monthly // 28 – 32 天
    case other   // 兜底：未知周期

    /// 界面展示顺序：周窗口是 Codex 的主额度窗口（与菜单栏自动选择逻辑一致），
    /// 排最前；其次月窗口、短窗口，未知周期兜底。
    /// 注意：存储顺序仍按窗口时长降序，这里只控制 UI 排列。
    var displayOrder: Int {
        switch self {
        case .weekly: return 0
        case .monthly: return 1
        case .short: return 2
        case .other: return 3
        }
    }
}

enum RateWindowRole: String, Sendable, Equatable, Codable {
    // app-server 的协议槽位，仅用于保持数据流稳定，不直接作为用户可见名称。
    case primary
    case secondary
}

extension RateWindowKind {
    /// 用户可理解的实际窗口周期。primary / secondary 只是协议字段，周期以分钟数为准。
    func displayName(windowMinutes: Double) -> String {
        switch self {
        case .weekly:
            return "周窗口"
        case .monthly:
            return "月窗口"
        case .short, .other:
            let days = windowMinutes / (24 * 60)
            if days >= 1, abs(days - days.rounded()) < 0.001 {
                return "\(Int(days.rounded())) 天窗口"
            }
            let hours = windowMinutes / 60
            if abs(hours - hours.rounded()) < 0.001 {
                return "\(Int(hours.rounded())) 小时窗口"
            }
            return "\(Int(windowMinutes.rounded())) 分钟窗口"
        }
    }
}

/// 一个用量窗口的完整信息。
struct RateWindow: Equatable, Sendable {
    let usedPercent: Double
    let windowMinutes: Double
    let resetsAt: Date
    let kind: RateWindowKind
    /// `rateLimitsByLimitId` 的稳定桶 ID；旧兼容视图没有此字段。
    let limitID: String?
    /// 服务端 `limitName`（如 "Codex 5h"、"Codex Weekly"），没有就为 nil。
    let label: String?
    let role: RateWindowRole

    var remainingPercent: Double {
        min(100.0, max(0.0, 100.0 - usedPercent))
    }

    var displayName: String {
        let period = kind.displayName(windowMinutes: windowMinutes)
        guard let label, !label.isEmpty else { return period }
        return "\(label) · \(period)"
    }

    /// 历史曲线使用的稳定标识。同一桶的 primary / secondary 必须分开。
    var streamID: String {
        let bucket = limitID ?? "legacy"
        return "\(bucket):\(role.rawValue):\(Int(windowMinutes.rounded()))"
    }

    /// 菜单栏卡片用的短周期名：周 / 月 / 5H / 3D。
    var periodShortName: String {
        switch kind {
        case .weekly: return "周"
        case .monthly: return "月"
        case .short, .other:
            let days = windowMinutes / (24 * 60)
            if days >= 1, abs(days - days.rounded()) < 0.001 {
                return "\(Int(days.rounded()))D"
            }
            let hours = windowMinutes / 60
            if abs(hours - hours.rounded()) < 0.001 {
                return "\(Int(hours.rounded()))H"
            }
            return "\(Int(windowMinutes.rounded()))m"
        }
    }

    /// 模型专用桶的紧凑名称（服务端 limitName 如 "GPT-5.3-Codex-Spark" → "Spark"）；
    /// 主额度桶（limitName 为空）返回 nil。
    var bucketShortName: String? {
        guard let label, !label.isEmpty else { return nil }
        let tokens = label
            .components(separatedBy: CharacterSet(charactersIn: "- "))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .filter { $0.lowercased() != "gpt" && $0.lowercased() != "codex" }
        guard !tokens.isEmpty else { return label }
        // 多段且最后一段是纯字母（产品后缀如 Spark / Mini）时，用后缀最简短。
        if tokens.count > 1, let last = tokens.last, last.allSatisfy(\.isLetter) {
            return last
        }
        return tokens.joined(separator: "·")
    }

    /// 菜单栏卡片标题：主额度只显示周期（周 / 5H）；
    /// 模型桶显示“模型·周期”（如 Spark·周、Spark·5H），避免与主额度同周期窗口混淆。
    var cardTitle: String {
        guard let bucket = bucketShortName else { return periodShortName }
        return "\(bucket)·\(periodShortName)"
    }
}

/// 服务端返回的可用额度重置券详情。应用只读展示，不调用消费接口。
struct ResetCreditDetail: Equatable, Sendable {
    let id: String
    let resetType: String
    let status: String
    let title: String?
    let description: String?
    let grantedAt: Date
    let expiresAt: Date?
}

struct ResetCreditInfo: Equatable, Sendable {
    /// 详情列表可能被截断，因此总数以此字段为准。
    let availableCount: Int
    let credits: [ResetCreditDetail]
}

/// Codex 服务返回的官方 `CreditsSnapshot`。`balance` 没有币种字段，不能解释为现金。
struct CreditsInfo: Equatable, Sendable {
    let hasCredits: Bool
    let unlimited: Bool
    /// 保留服务端原始文本，避免落库时因浮点转换损失精度。
    let balance: String?

    var numericBalance: Double? {
        guard let balance,
              let decimal = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        let value = NSDecimalNumber(decimal: decimal).doubleValue
        return value.isFinite && value >= 0 ? value : nil
    }

    var isAvailable: Bool {
        if unlimited { return true }
        guard hasCredits else { return false }
        if let numericBalance { return numericBalance > 0 }
        return true
    }

    var displayText: String {
        if unlimited { return "Unlimited" }
        if let numericBalance {
            return "\(QuotaSnapshot.format(percent: numericBalance)) Credits"
        }
        return hasCredits ? "Available" : "—"
    }

    var compactValueText: String {
        if unlimited { return "Unlimited" }
        if let numericBalance { return QuotaSnapshot.format(percent: numericBalance) }
        return hasCredits ? "Available" : "—"
    }
}

struct QuotaSnapshot: Equatable, Sendable {
    /// 按窗口长度降序排好的所有窗口（长 → 短）。
    let windows: [RateWindow]
    /// `rateLimitsByLimitId` 中成功解析出的真实桶数量。
    let additionalBucketCount: Int
    /// `rateLimitResetCredits` 摘要，没有就 nil。
    let resetCredits: ResetCreditInfo?
    /// `RateLimitSnapshot.credits`，没有返回就为 nil。
    let credits: CreditsInfo?
    let observedAt: Date
    let source: Source
    var installation: CodexInstallation? = nil

    enum Source: String, Sendable {
        case appServer = "Codex 服务"
        case sessionLog = "本地会话"
        /// 离线/刷新失败时从本地历史库还原的最近一次快照（非实时）。
        case historyCache = "历史缓存"
    }

    /// 默认显示的窗口：按长度降序的第一个。`displayWindow` 会进一步按用户偏好过滤。
    var primaryWindow: RateWindow? { windows.first }

    /// UI 展示顺序：周窗口（主额度）→ 月窗口 → 短窗口 → 其他；
    /// 同级按窗口时长降序，再按 limitID / role 保证顺序稳定。
    var displayOrderedWindows: [RateWindow] {
        windows.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind.displayOrder < rhs.kind.displayOrder
            }
            if lhs.windowMinutes != rhs.windowMinutes {
                return lhs.windowMinutes > rhs.windowMinutes
            }
            if lhs.limitID != rhs.limitID {
                return (lhs.limitID ?? "") < (rhs.limitID ?? "")
            }
            return lhs.role.rawValue < rhs.role.rawValue
        }
    }

    var isStale: Bool {
        switch source {
        case .appServer:
            // app-server 是实时数据，"陈旧" 不适用，强制 false。
            return false
        case .sessionLog:
            // 来自本地会话的回退数据，按更严格的阈值判定。
            return Date().timeIntervalSince(observedAt) > 5 * 60
        case .historyCache:
            // 历史缓存本身就是非实时数据，一律视为陈旧（界面会标注数据时间）。
            return true
        }
    }

    /// 保留文本格式化逻辑（菜单栏 / 浮层都使用）。
    /// 依赖 `primaryWindow`。
    var remainingPercentText: String {
        guard let window = primaryWindow else { return "0" }
        return Self.format(percent: window.remainingPercent)
    }

    static func format(percent: Double) -> String {
        var text = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            percent
        )
        while text.last == "0" {
            text.removeLast()
        }
        if text.last == "." {
            text.removeLast()
        }
        return text
    }
}

/// 错误归类：决定错误提示该建议“检查网络”还是“重新登录”，避免把网络抖动误当登录失效。
enum QuotaErrorKind: Sendable, Equatable {
    case auth
    case network
    case other
}

enum QuotaError: LocalizedError, Sendable {
    case noCodexBinary
    /// 用户在设置中明确选择的安装已不可用（被卸载/移动/失去执行权限）。
    case selectedBinaryUnavailable(String)
    case appServer(String)
    /// 服务端没有返回任何可用窗口（旧版叫 noWeeklyWindow，但实际应该是“没有任何窗口”）。
    case noUsableWindow

    var errorDescription: String? {
        switch self {
        case .noCodexBinary:
            return "未检测到 Codex"
        case .selectedBinaryUnavailable(let path):
            return "设置中选择的 Codex 已不可用（\(path)），请在设置中重新选择"
        case .appServer(let message):
            return "读取额度失败：\(message)"
        case .noUsableWindow:
            return "服务未返回额度数据"
        }
    }

    var kind: QuotaErrorKind { Self.classify(message: errorDescription ?? "") }

    /// 从错误文本归类。认证类错误在令牌真正失效时出现；但代理/VPN 连不上
    /// auth.openai.com 时令牌刷新失败也会报“authentication required”，
    /// 因此认证类提示里也会提醒先检查网络。
    static func classify(message: String) -> QuotaErrorKind {
        let lower = message.lowercased()
        let authMarkers = [
            "authentication required", "unauthorized", "invalid_token",
            "not logged in", "login required", "credential", "authenticate",
            "401"
        ]
        if authMarkers.contains(where: { lower.contains($0) }) { return .auth }
        let networkMarkers = [
            "timeout", "timed out", "请求超时", "connection", "network",
            "dns", "proxy", "tls", "unreachable", "eof", "broken pipe",
            "reset by peer", "offline", "进程退出", "i/o", "refused",
            "not connected", "连接", "超时", "网络"
        ]
        if networkMarkers.contains(where: { lower.contains($0) }) { return .network }
        return .other
    }
}
