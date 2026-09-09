import Foundation
import Testing
@testable import CodexQuota

@Test func proxySettingsRespectEnableFlagsAndAutomaticModes() {
    let disabled = SystemProxyConfiguration.parse([
        "HTTPEnable": 0, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890
    ])
    #expect(disabled.entries.isEmpty)
    #expect(disabled.summary == "未启用全局系统代理")
    let automatic = SystemProxyConfiguration.parse([
        "ProxyAutoConfigEnable": 1, "ProxyAutoDiscoveryEnable": 1
    ])
    #expect(automatic.entries.isEmpty)
    #expect(automatic.summary.contains("PAC"))
    #expect(automatic.summary.contains("自动发现"))
    #expect(!SystemProxyConfiguration.parse(nil).isReadable)
    #expect(SystemProxyConfiguration.parse([:]).isReadable)
}

@Test func proxySettingsRejectInvalidPortsWithoutHidingEnabledBrokenConfiguration() {
    for port in [-1, 0, 65536, Int.max] {
        let proxy = SystemProxyConfiguration.parse([
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port
        ])
        #expect(proxy.entries.isEmpty)
        #expect(proxy.invalidProtocols == ["HTTPS"])
        #expect(proxy.summary == "已启用：HTTPS")
    }
    let valid = SystemProxyConfiguration.parse([
        "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7890
    ])
    #expect(valid.entries.count == 1)
    #expect(valid.invalidProtocols.isEmpty)
}

@Test func onlyLoopbackProxyHostsAreEligibleForTCPChecks() {
    for host in ["localhost", "127.0.0.1", "127.1.2.3", "::1", "[::1]"] {
        #expect(ProxyEntry(label: "HTTPS", host: host, port: 7890).isLocal)
    }
    for host in ["proxy.example", "localhost.example", "127.evil.example", "127.0.0.999", "192.168.1.1", "2001:db8::1"] {
        #expect(!ProxyEntry(label: "HTTPS", host: host, port: 7890).isLocal)
    }
    #expect(ProxyEntry(label: "HTTPS", host: "::1", port: 7890).value == "[::1]:7890")
    #expect(ProxyEntry(label: "HTTPS", host: "[::1]", port: 7890).value == "[::1]:7890")
}

@Test func routeEvidenceDescribesOnlyTheSampledRoute() {
    let tunnel = RouteEvidence.parse("route to: 1.1.1.1\n interface: utun42\n flags: <UP>")
    #expect(tunnel == .interface("utun42"))
    #expect(tunnel.isTunnel)
    #expect(tunnel.summary.contains("隧道路由"))
    #expect(!RouteEvidence.parse("interface: en0").isTunnel)
    #expect(!RouteEvidence.parse("interface: utun-helper").isTunnel)
    #expect(RouteEvidence.parse("route lookup failed") == .unavailable)
    #expect(RouteEvidence.parse("interface: invalid extra output") == .unavailable)
    #expect(RouteEvidence.unavailable.summary.contains("未能读取"))
}

@Test func anonymousProbeConfigurationOnlyBypassesSystemProxyWhenRequested() {
    for direct in [false, true] {
        let config = ConnectionDiagnostics.probeConfiguration(direct: direct)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(!config.httpShouldSetCookies)
        if direct {
            #expect(config.connectionProxyDictionary?.isEmpty == true)
        } else {
            #expect(config.connectionProxyDictionary == nil)
        }
    }
}

private func networkFixture(login: String = "已登录（ChatGPT）", failures: [String] = []) -> ConnectionReport {
    let endpoints = (ConnectionDiagnostics.baselineEndpoints + ConnectionDiagnostics.proxiedEndpoints).map { spec in
        EndpointProbe(name: spec.name, url: spec.url, direct: spec.url == "https://www.baidu.com",
                      status: failures.contains(spec.url) ? .unreachable("超时") : .reachable("HTTP 403 · 0.1s"))
    }
    return ConnectionReport(proxy: .parse([:]), route: .interface("utun42"), endpoints: endpoints,
                            codexLoginStatus: login, conclusion: "", verdict: .testing, isComplete: false)
}

@Test func tunWithoutSystemProxyIsNotReportedAsAProxyFailure() {
    let result = ConnectionDiagnostics.assess(networkFixture())
    #expect(result.proxy.entries.isEmpty)
    #expect(result.route.isTunnel)
    #expect(result.verdict == .ok)
    #expect(result.serviceReachable == true)
    #expect(result.conclusion.contains("HTTP 响应"))
    #expect(!result.conclusion.contains("网络正常"))
    #expect(result.isComplete)
}

@Test func chatGPTAndAuthenticationFailuresCannotBeHiddenByAnAPISuccess() {
    for url in ["https://chatgpt.com", "https://auth.openai.com", "https://api.openai.com"] {
        let result = ConnectionDiagnostics.assess(networkFixture(failures: [url]))
        #expect(result.verdict == .networkIssue)
        #expect(result.serviceReachable == false)
        #expect(result.nextStep.contains("TUN/VPN"))
        #expect(result.verdict != .needsLogin)
    }
}

@Test func failedControlSitesDoNotDisproveSuccessfulTargetSiteResponses() {
    let result = ConnectionDiagnostics.assess(networkFixture(failures: ["https://www.baidu.com", "https://www.google.com"]))
    #expect(result.verdict == .ok)
    #expect(result.serviceReachable == true)
}

@Test func unknownLoginStatusIsNotTreatedAsHealthyOrLoggedOut() {
    for status in ["未知（未找到 Codex）", "检测失败", "未知（无输出）"] {
        let result = ConnectionDiagnostics.assess(networkFixture(login: status))
        #expect(result.verdict == .unconfirmed)
        #expect(result.serviceReachable == true)
        #expect(result.conclusion.contains("未确认"))
    }
    #expect(ConnectionDiagnostics.describeCodexLoginStatus("Unable to check whether logged in") == "未知（无法识别输出）")
}

@Test func knownLogoutOnlyOffersLoginAfterTargetConnectivityIsVerified() {
    #expect(ConnectionDiagnostics.assess(networkFixture(login: "未登录")).verdict == .needsLogin)
    #expect(ConnectionDiagnostics.assess(networkFixture(login: "未登录", failures: ["https://auth.openai.com"])).verdict == .networkIssue)
}

@Test func missingTargetResultsAndRouteReadFailureRemainDistinct() {
    var fixture = networkFixture()
    fixture.endpoints.removeAll { $0.url == "https://chatgpt.com" }
    #expect(ConnectionDiagnostics.assess(fixture).verdict == .unconfirmed)
    #expect(fixture.serviceReachable == nil)
    fixture = networkFixture()
    fixture.route = .unavailable
    #expect(ConnectionDiagnostics.assess(fixture).verdict == .ok)
}

@Test func unsuccessfulTCPCheckIsNotProofThatAProxyNodeIsBroken() {
    var fixture = networkFixture(failures: ["https://auth.openai.com"])
    fixture.proxy.entries = [ProxyEntry(label: "HTTPS", host: "127.0.0.1", port: 7890, portListening: false)]
    let result = ConnectionDiagnostics.assess(fixture)
    #expect(result.nextStep.contains("TCP"))
    #expect(result.nextStep.contains("不能证明节点失效"))
    fixture.endpoints = networkFixture().endpoints
    #expect(ConnectionDiagnostics.assess(fixture).verdict == .ok)
}

private actor DiagnosticQuotaProvider: QuotaProviding {
    private(set) var calls = 0
    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot {
        calls += 1
        throw QuotaError.appServer("controlled quota failure")
    }
    func inspectInstallations() async -> [CodexInstallation] { [] }
}

@MainActor
private func waitForDiagnosticState(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(2)
    while !condition() && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
}

@MainActor
@Test func quotaRefreshFailurePreservesTimestampedDiagnosticEvidence() async throws {
    let suite = "NetworkEvidenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let report = ConnectionDiagnostics.assess(networkFixture())
    let model = AppModel(provider: DiagnosticQuotaProvider(), defaults: defaults, diagnoseConnection: { _, update in
        await update(report)
        return report
    })
    model.testConnection()
    try await waitForDiagnosticState { !model.isRunningConnectionTest }
    model.refresh()
    try await waitForDiagnosticState { !model.isRefreshing }
    #expect(model.errorMessage != nil)
    #expect(model.connectionReport == report)
}

@MainActor
@Test func manualDiagnosticRefreshRequiresConfirmedLoginAsWellAsConnectivity() async throws {
    for login in ["未登录", "未知（未找到 Codex）", "已登录（ChatGPT）"] {
        let suite = "NetworkLoginTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = DiagnosticQuotaProvider()
        let report = ConnectionDiagnostics.assess(networkFixture(login: login))
        let model = AppModel(provider: provider, defaults: defaults, diagnoseConnection: { _, update in
            await update(report)
            return report
        })
        model.testConnection(andRefreshQuotaOnHealthy: true)
        try await waitForDiagnosticState { !model.isRunningConnectionTest && !model.isRefreshing }
        #expect(await provider.calls == (login.hasPrefix("已登录") ? 1 : 0))
        #expect(model.connectionReport == report)
    }
}

private actor DiagnosticGate {
    private var calls = 0
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var waiting = false
    private(set) var firstFinished = false
    func nextCall() -> Int { calls += 1; return calls }
    func suspendFirst() async {
        waiting = true
        await withCheckedContinuation { continuation = $0 }
    }
    func resumeFirst() { continuation?.resume(); continuation = nil }
    func finishFirst() { firstFinished = true }
}

@MainActor
@Test func oldAccountDiagnosticCannotOverwriteANewerAccountReport() async throws {
    let suite = "NetworkAccountTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let gate = DiagnosticGate()
    let old = ConnectionDiagnostics.assess(networkFixture())
    let new = ConnectionDiagnostics.assess(networkFixture(login: "未登录"))
    let model = AppModel(provider: DiagnosticQuotaProvider(), defaults: defaults, diagnoseConnection: { _, update in
        if await gate.nextCall() == 1 {
            await gate.suspendFirst()
            await update(old)
            await gate.finishFirst()
            return old
        }
        await update(new)
        return new
    })
    model.testConnection()
    let deadline = Date().addingTimeInterval(2)
    while !(await gate.waiting) && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await gate.waiting)
    model.selectedInstallationID = "/fixture/another-codex"
    #expect(model.connectionReport == nil)
    #expect(!model.isRunningConnectionTest)
    model.testConnection()
    try await waitForDiagnosticState { !model.isRunningConnectionTest }
    #expect(model.connectionReport == new)
    await gate.resumeFirst()
    let end = Date().addingTimeInterval(2)
    while !(await gate.firstFinished) && Date() < end { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(20))
    #expect(await gate.firstFinished)
    #expect(model.connectionReport == new)
    #expect(!model.isRunningConnectionTest)
}
