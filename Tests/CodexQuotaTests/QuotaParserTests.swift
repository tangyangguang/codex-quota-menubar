import Foundation
import Testing
@testable import CodexQuota

// MARK: - 现有核心场景

@Test func parsesOfficialAppServerWeeklyWindow() throws {
    let json = """
    {"id":2,"result":{"rateLimits":{
      "primary":{"usedPercent":56.7321,"windowDurationMins":10080,"resetsAt":1785635488},
      "secondary":null
    }}}
    """
    let snapshot = try QuotaParser.appServerSnapshot(
        from: Data(json.utf8),
        observedAt: Date(timeIntervalSince1970: 123)
    )
    let primary = try #require(snapshot.windows.first)
    #expect(primary.kind == .weekly)
    #expect(primary.remainingPercent == 43.2679)
    #expect(snapshot.remainingPercentText == "43.27")
    #expect(primary.resetsAt == Date(timeIntervalSince1970: 1785635488))
    #expect(snapshot.source == .appServer)
}

@Test func choosesWeeklyWindowFromLegacyLog() throws {
    let json = """
    {"timestamp":"2026-07-14T15:24:44.199Z","type":"event_msg","payload":{
      "type":"token_count",
      "rate_limits":{
        "primary":{"used_percent":2.0,"window_minutes":300,"resets_at":1784620000},
        "secondary":{"used_percent":26.0,"window_minutes":10080,"resets_at":1784627847}
      }
    }}
    """
    let snapshot = try #require(QuotaParser.logSnapshot(from: Data(json.utf8)))
    let primary = try #require(snapshot.windows.first)
    #expect(primary.kind == .weekly)
    #expect(primary.remainingPercent == 74)
    #expect(snapshot.remainingPercentText == "74")
    #expect(snapshot.source == .sessionLog)
}

@Test func displaysAtMostTwoFractionDigits() {
    #expect(QuotaSnapshot.format(percent: 43.2) == "43.2")
    #expect(QuotaSnapshot.format(percent: 43.2679) == "43.27")
    #expect(QuotaSnapshot.format(percent: 100) == "100")
    #expect(QuotaSnapshot.format(percent: 0) == "0")
}

@Test func choosesSevenDayWindowInsteadOfLongerWindow() throws {
    let json = """
    {"id":3,"result":{"rateLimits":{
      "primary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":1785635488},
      "secondary":{"usedPercent":80,"windowDurationMins":43200,"resetsAt":1787635488}
    }}}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    #expect(snapshot.windows.count == 2)
    // 排序：长在前（monthly=43200），weekly=10080 在后
    #expect(snapshot.windows[0].kind == .monthly)
    #expect(snapshot.windows[1].kind == .weekly)
}

@Test func parsesAccountAndTimestampWithoutFractionalSeconds() throws {
    let accountJSON = """
    {"id":2,"result":{"account":{"type":"chatgpt","email":"user@example.com","planType":"plus"},"requiresOpenaiAuth":true,"workspaceRouting":{"chatgptAccountId":"account-123"}}}
    """
    let account = try #require(QuotaParser.accountInfo(from: Data(accountJSON.utf8)))
    #expect(account.email == "user@example.com")
    #expect(account.planType == "plus")
    #expect(account.accountType == "chatgpt")
    #expect(account.chatgptAccountID == "account-123")
    #expect(account.requiresOpenaiAuth == true)

    let logJSON = """
    {"timestamp":"2026-07-14T15:24:44Z","payload":{"rate_limits":{
      "secondary":{"used_percent":26,"window_minutes":10080,"resets_at":1784627847}
    }}}
    """
    let snapshot = try #require(QuotaParser.logSnapshot(from: Data(logJSON.utf8)))
    #expect(snapshot.observedAt == ISO8601DateFormatter().date(from: "2026-07-14T15:24:44Z"))
}

@Test func rejectsEmptyRateLimitsResponse() {
    let json = """
    {"id":2,"result":{"rateLimits":{
      "primary":null,
      "secondary":null
    }}}
    """
    #expect(throws: QuotaError.self) {
        try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    }
}

// MARK: - 新增：月窗口与多窗口

@Test func freePlanReturnsMonthlyWindow() throws {
    let json = """
    {"id":3,"result":{"rateLimits":{
      "primary":{"usedPercent":12,"windowDurationMins":43200,"resetsAt":1787635488},
      "secondary":{"usedPercent":5,"windowDurationMins":300,"resetsAt":1785635488}
    }}}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    // 排序后：monthly 在前，short 在后
    #expect(snapshot.windows.count == 2)
    #expect(snapshot.windows[0].kind == .monthly)
    #expect(snapshot.windows[0].remainingPercent == 88)
    #expect(snapshot.windows[1].kind == .short)
    #expect(snapshot.windows[1].remainingPercent == 95)
}

@Test func selectWindowPicksWeeklyBeforeMonthly() throws {
    let json = """
    {"id":3,"result":{"rateLimits":{
      "primary":{"usedPercent":10,"windowDurationMins":10080,"resetsAt":1785635488},
      "secondary":{"usedPercent":20,"windowDurationMins":43200,"resetsAt":1787635488}
    }}}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    #expect(AppModel.selectWindow(from: snapshot.windows)?.kind == .weekly)
}

@Test func selectWindowFallsBackToMonthlyWhenWeeklyMissing() throws {
    // 只有月窗口时，自动选择回退到月
    let json = """
    {"id":3,"result":{"rateLimits":{
      "primary":{"usedPercent":20,"windowDurationMins":43200,"resetsAt":1787635488},
      "secondary":null
    }}}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    #expect(AppModel.selectWindow(from: snapshot.windows)?.kind == .monthly)
}

@Test func parseAllWindowsFromByLimitIdMap() throws {
    let json = """
    {"id":3,"result":{
      "rateLimits":{
        "primary":null,
        "secondary":null
      },
      "rateLimitsByLimitId":{
        "codex":{
          "limitName":"Codex 5h",
          "primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1785635488},
          "secondary":{"usedPercent":40,"windowDurationMins":43200,"resetsAt":1787635488}
        }
      }
    }}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    #expect(snapshot.windows.count == 2)
    #expect(snapshot.additionalBucketCount == 1)
    let matching = snapshot.windows.first { $0.limitID == "codex" && $0.role == .primary }
    #expect(matching?.label == "Codex 5h")
    #expect(matching?.displayName == "Codex 5h · 5 小时窗口")
    let secondary = snapshot.windows.first { $0.limitID == "codex" && $0.role == .secondary }
    #expect(secondary?.displayName == "Codex 5h · 月窗口")
    #expect(!snapshot.windows.contains { $0.displayName.contains("次级") })
}

@Test func multiBucketViewDoesNotDuplicateLegacyMirror() throws {
    let json = """
    {"id":3,"result":{
      "rateLimits":{
        "primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1785635488}
      },
      "rateLimitsByLimitId":{
        "codex":{
          "limitName":"Codex",
          "primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1785635488}
        }
      }
    }}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.additionalBucketCount == 1)
    #expect(snapshot.windows[0].streamID == "codex:primary:300")
}

@Test func parsesResetCredits() throws {
    let json = """
    {"id":3,"result":{
      "rateLimits":{
        "primary":{"usedPercent":10,"windowDurationMins":43200,"resetsAt":1787635488}
      },
      "rateLimitResetCredits":{
        "availableCount":3,
        "credits":[
          {
            "id":"credit-1",
            "resetType":"rate_limit",
            "status":"available",
            "title":"Codex reset",
            "description":"One reset",
            "grantedAt":1788000000,
            "expiresAt":1789000000
          }
        ]
      }
    }}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    let credits = try #require(snapshot.resetCredits)
    #expect(credits.availableCount == 3)
    #expect(credits.credits.count == 1)
    #expect(credits.credits[0].title == "Codex reset")
    #expect(credits.credits[0].grantedAt == Date(timeIntervalSince1970: 1788000000))
    #expect(credits.credits[0].expiresAt == Date(timeIntervalSince1970: 1789000000))
}

@Test func parsesOfficialCreditsWithoutTreatingBalanceAsCurrency() throws {
    let json = """
    {"id":3,"result":{
      "rateLimits":{
        "primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1787635488},
        "credits":{"hasCredits":true,"unlimited":false,"balance":"38.50"}
      }
    }}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    let credits = try #require(snapshot.credits)
    #expect(credits.hasCredits)
    #expect(!credits.unlimited)
    #expect(credits.balance == "38.50")
    #expect(credits.numericBalance == 38.5)
    #expect(credits.isAvailable)
}

@Test func parsesCreditsFromMultiBucketWhenLegacyViewOmitsThem() throws {
    let json = """
    {"id":3,"result":{
      "rateLimits":{"primary":null,"secondary":null},
      "rateLimitsByLimitId":{
        "codex":{
          "primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":1785635488},
          "credits":{"hasCredits":true,"unlimited":true,"balance":null}
        }
      }
    }}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    let credits = try #require(snapshot.credits)
    #expect(credits.unlimited)
    #expect(credits.balance == nil)
    #expect(credits.isAvailable)
}

@Test func zeroCreditsAreKnownButNotAvailable() {
    let credits = CreditsInfo(hasCredits: true, unlimited: false, balance: "0")
    #expect(credits.numericBalance == 0)
    #expect(!credits.isAvailable)
}

@Test func toleratesResetCreditsWithoutDetails() throws {
    let json = """
    {"id":3,"result":{
      "rateLimits":{
        "primary":{"usedPercent":10,"windowDurationMins":43200,"resetsAt":1787635488}
      },
      "rateLimitResetCredits":{"availableCount":1}
    }}
    """
    let snapshot = try QuotaParser.appServerSnapshot(from: Data(json.utf8))
    let credits = try #require(snapshot.resetCredits)
    #expect(credits.availableCount == 1)
    #expect(credits.credits.isEmpty)
}

@Test func parsesBedrockAccountWithCredentialSource() throws {
    let json = """
    {"id":2,"result":{"account":{"type":"amazonBedrock","credentialSource":"env"}}}
    """
    let info = try #require(QuotaParser.accountInfo(from: Data(json.utf8)))
    #expect(info.accountType == "amazonBedrock")
    #expect(info.credentialSource == "env")
    #expect(info.email == nil)
    #expect(info.planType == nil)
    #expect(info.requiresOpenaiAuth == false)
}

@Test func parsesApiKeyAccountWithNoEmail() throws {
    let json = """
    {"id":2,"result":{"account":{"type":"apiKey"}}}
    """
    let info = try #require(QuotaParser.accountInfo(from: Data(json.utf8)))
    #expect(info.accountType == "apiKey")
    #expect(info.email == nil)
    #expect(info.planType == nil)
}

@Test func classifyWindowMinutes() {
    #expect(QuotaParser.classify(windowMinutes: 300) == .short)
    #expect(QuotaParser.classify(windowMinutes: 60) == .short)
    #expect(QuotaParser.classify(windowMinutes: 6 * 24 * 60) == .weekly)
    #expect(QuotaParser.classify(windowMinutes: 7 * 24 * 60) == .weekly)
    #expect(QuotaParser.classify(windowMinutes: 8 * 24 * 60) == .weekly)
    #expect(QuotaParser.classify(windowMinutes: 28 * 24 * 60) == .monthly)
    #expect(QuotaParser.classify(windowMinutes: 30 * 24 * 60) == .monthly)
    #expect(QuotaParser.classify(windowMinutes: 32 * 24 * 60) == .monthly)
    #expect(QuotaParser.classify(windowMinutes: 365 * 24 * 60) == .other)
    #expect(QuotaParser.classify(windowMinutes: 2 * 24 * 60) == .other)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CODEX_QUOTA_LIVE_TEST"] == "1"))
func readsLiveQuotaThroughSupportedAppServer() async throws {
    let snapshot = try await QuotaProvider().fetch()
    #expect(snapshot.source == .appServer)
    #expect(!snapshot.windows.isEmpty)
    #expect((0...100).contains(snapshot.windows[0].remainingPercent))
    #expect(snapshot.windows[0].resetsAt > Date())
}

@Test func cardTitleDistinguishesMainAndModelBucketsAcrossPlans() {
    let now = Date().addingTimeInterval(3600)
    func window(_ minutes: Double, _ label: String?, _ limitID: String?, _ role: RateWindowRole) -> RateWindow {
        RateWindow(
            usedPercent: 10,
            windowMinutes: minutes,
            resetsAt: now,
            kind: QuotaParser.classify(windowMinutes: minutes),
            limitID: limitID,
            label: label,
            role: role
        )
    }
    // Pro 套餐：主桶周窗口 + 模型桶（Spark）5H 与周窗口
    #expect(window(10080, nil, "codex", .primary).cardTitle == "周")
    #expect(window(300, "GPT-5.3-Codex-Spark", "codex_bengalfox", .primary).cardTitle == "Spark·5H")
    #expect(window(10080, "GPT-5.3-Codex-Spark", "codex_bengalfox", .secondary).cardTitle == "Spark·周")
    // Plus 套餐：主桶也有 5H，与模型桶 5H 必须可区分
    #expect(window(300, nil, "codex", .primary).cardTitle == "5H")
    // 只有版本号、无产品后缀的模型名
    #expect(window(300, "GPT-5-Codex", "codex_foo", .primary).cardTitle == "5·5H")
    // 月窗口
    #expect(window(43200, nil, "codex", .primary).cardTitle == "月")
}

@Test func displaysAllCurrentOfficialPlanTypesWithoutRawInternalNames() {
    #expect(CodexInstallation.displayName(forPlan: "self_serve_business_prolite") == "Business Pro Lite")
    #expect(CodexInstallation.displayName(forPlan: "enterprise_cbp_automation") == "Enterprise")
    #expect(CodexInstallation.displayName(forPlan: "ent26") == "Enterprise")
    #expect(CodexInstallation.displayName(forPlan: "edu_plus") == "Edu Plus")
    #expect(CodexInstallation.displayName(forPlan: "edu_pro") == "Edu Pro")
    #expect(CodexInstallation.displayName(forPlan: "unknown") == "未识别")
}

@Test func errorClassificationDistinguishesAuthAndNetwork() {
    // 真实 app-server 认证错误（令牌刷新失败/未登录）
    #expect(QuotaError.classify(message: "codex account authentication required to read rate limits") == .auth)
    #expect(QuotaError.classify(message: "unauthorized: 401") == .auth)
    // 网络/代理抖动：不应建议重新登录
    #expect(QuotaError.classify(message: "请求超时") == .network)
    #expect(QuotaError.classify(message: "The network connection was lost") == .network)
    #expect(QuotaError.classify(message: "进程退出（1）") == .network)
    // 其他
    #expect(QuotaError.classify(message: "服务未返回额度数据") == .other)
}
