import Foundation
import CFNetwork
import Network

/// 一个端点的探测结果。
struct EndpointProbe: Equatable, Sendable, Identifiable {
    let name: String
    let url: String
    /// 仅跳过系统代理设置；不会绕过 TUN/VPN 路由，不能据此声称物理直连。
    let direct: Bool
    var status: Status
    var id: String { url }

    enum Status: Equatable, Sendable {
        case testing
        case reachable(String)   // 如 "HTTP 403 · 0.8s"
        case unreachable(String) // 如 "超时"
    }
}

/// 一条系统代理配置（如 HTTP → 127.0.0.1:7892）。
struct ProxyEntry: Identifiable, Equatable, Sendable {
    let label: String        // HTTP / HTTPS / SOCKS
    let host: String
    let port: Int
    /// 回环地址的 TCP 连接结果；nil = 未检测或远端地址。不是代理转发能力测试。
    var portListening: Bool?
    var id: String { label }
    var value: String { host.contains(":") && !host.hasPrefix("[") ? "[\(host)]:\(port)" : "\(host):\(port)" }
    var isLocal: Bool {
        if ["localhost", "::1", "[::1]"].contains(host.lowercased()) { return true }
        let octets = host.split(separator: ".")
        return octets.count == 4 && octets.first == "127"
            && octets.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}

/// 一次完整连接诊断的结果。检测过程中也会以“部分填充”的形式流式回传。
struct ConnectionReport: Equatable, Sendable {
    var proxy: SystemProxyConfiguration
    var route: RouteEvidence = .checking
    var endpoints: [EndpointProbe]
    var codexLoginStatus: String
    var conclusion: String
    var nextStep: String = ""
    var verdict: Verdict
    var isComplete: Bool
    var startedAt = Date()

    /// All three target sites must respond; a successful API probe cannot hide a ChatGPT failure.
    var serviceReachable: Bool? {
        let states = ConnectionDiagnostics.serviceURLs.map { url in endpoints.first { $0.url == url }?.status }
        if states.contains(where: { if case .unreachable = $0 { return true }; return false }) { return false }
        return states.allSatisfy { $0?.isReachable == true } ? true : nil
    }

    enum Verdict: Equatable, Sendable {
        case testing
        case networkIssue
        case needsLogin
        case unconfirmed
        case ok
    }
}

typealias ConnectionReportUpdate = @Sendable (ConnectionReport) async -> Void
typealias ConnectionDiagnosticRunner = @Sendable (String?, @escaping ConnectionReportUpdate) async -> ConnectionReport

/// 只读诊断：分层探测网络/代理/OpenAI 可达性与 Codex 登录状态。
/// 不修改任何状态、不使用任何登录凭证，供网络面板和认证错误自动甄别共用。
///
/// 分别展示系统代理配置、抽样路由、匿名 HTTP 响应和本机登录状态。
/// 不把配置或路由线索冒充实际出口，不把站点探测失败直接归因于断网或代理节点。
enum ConnectionDiagnostics {
    /// 按系统网络设置探测；没有系统代理时也可能经过 TUN/VPN。
    static let proxiedEndpoints: [(name: String, url: String)] = [
        ("Google（国外对照）", "https://www.google.com"),
        ("OpenAI 认证", "https://auth.openai.com"),
        ("OpenAI API", "https://api.openai.com"),
        ("ChatGPT", "https://chatgpt.com")
    ]
    /// 跳过系统代理的对照探测，不绕过 TUN/VPN，不单独用于断言整机断网。
    static let baselineEndpoints: [(name: String, url: String)] = [
        ("百度（网络对照）", "https://www.baidu.com")
    ]
    static let serviceURLs = ["https://auth.openai.com", "https://api.openai.com", "https://chatgpt.com"]

    /// 认证错误必须以认证域名自身是否可达来甄别；API 可达不能替代 auth.openai.com，
    /// 否则“API 可达但认证域名被代理阻断”会被误报为登录失效。
    static func authenticationServerReachable() async -> Bool {
        await probe("https://auth.openai.com", direct: false).0
    }

    static func authenticationFailureKind(
        authenticationServerReachable: Bool
    ) -> QuotaErrorKind {
        authenticationServerReachable ? .auth : .network
    }

    /// 检测开始前的骨架报告：结构完整、所有项目为检测中，供 UI 立即渲染。
    static func skeletonReport() -> ConnectionReport {
        let specs = endpointSpecs()
        return ConnectionReport(
            proxy: currentProxyConfiguration(),
            endpoints: specs.map { EndpointProbe(name: $0.name, url: $0.url, direct: $0.direct, status: .testing) },
            codexLoginStatus: "检测中…",
            conclusion: "正在检测网络与代理…",
            verdict: .testing,
            isComplete: false
        )
    }

    /// 完整诊断：代理信息 + 端口探测 + 分层端点探测 + codex 登录状态 + 结论。
    /// 每完成一个项目就通过 onUpdate 回传一次部分报告，UI 可逐项填充。
    static func runFullReport(
        codexBinary: String?,
        onUpdate: @escaping ConnectionReportUpdate = { _ in }
    ) async -> ConnectionReport {
        let specs = endpointSpecs()
        var report = skeletonReport()
        await onUpdate(report)
        report.route = await localRouteEvidence()
        await onUpdate(report)

        await withTaskGroup(of: (Int, Bool, String).self) { group in
            for (index, spec) in specs.enumerated() {
                group.addTask {
                    let start = Date()
                    let (ok, detail) = await probe(spec.url, direct: spec.direct)
                    let elapsed = Date().timeIntervalSince(start)
                    let text = ok ? "HTTP \(detail) · \(String(format: "%.1f", elapsed))s" : detail
                    return (index, ok, text)
                }
            }
            for await (index, ok, text) in group {
                report.endpoints[index].status = ok ? .reachable(text) : .unreachable(text)
                await onUpdate(report)
            }
        }
        // Only connect to explicitly configured loopback ports, not arbitrary remote proxy hosts.
        for index in report.proxy.entries.indices {
            let entry = report.proxy.entries[index]
            guard entry.isLocal else { continue }
            report.proxy.entries[index].portListening = await tcpPortOpen(host: entry.host, port: entry.port)
            await onUpdate(report)
        }
        report.conclusion = "正在检查本机登录状态…"
        await onUpdate(report)
        report.codexLoginStatus = await codexLoginStatus(binary: codexBinary)
        report = assess(report)
        await onUpdate(report)
        return report
    }

    private static func endpointSpecs() -> [(name: String, url: String, direct: Bool)] {
        baselineEndpoints.map { ($0.name, $0.url, true) }
            + proxiedEndpoints.map { ($0.name, $0.url, false) }
    }

    // MARK: - 系统代理

    private static func currentProxyConfiguration() -> SystemProxyConfiguration {
        let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
        return SystemProxyConfiguration.parse(raw as? [String: Any])
    }

    /// Numeric local route lookup only: no DNS request, no connection to the reference address.
    static func localRouteEvidence() async -> RouteEvidence {
        guard let output = try? await runProcess(path: "/sbin/route", arguments: ["-n", "get", RouteEvidence.referenceAddress], timeout: 2) else {
            return .unavailable
        }
        return RouteEvidence.parse(output)
    }

    /// Pure interpretation of observed results, shared by production and offline regression tests.
    static func assess(_ input: ConnectionReport) -> ConnectionReport {
        var report = input
        report.isComplete = true
        guard let reachable = report.serviceReachable else {
            report.verdict = .unconfirmed
            report.conclusion = "目标站点尚未完成验证。"
            report.nextStep = "请重新检测；未完成的项目不能按成功处理。"
            return report
        }
        if !reachable {
            report.verdict = .networkIssue
            let failed = report.endpoints.filter {
                guard serviceURLs.contains($0.url) else { return false }
                if case .unreachable = $0.status { return true }
                return false
            }.map(\.name)
            report.conclusion = "目标站点探测未通过：" + failed.joined(separator: "、") + "。"
            if report.proxy.entries.contains(where: { $0.isLocal && $0.portListening == false }) {
                report.nextStep = "本地代理 TCP 连接也失败，请先检查客户端端口设置；这不能证明节点失效。"
            } else if report.route.isTunnel {
                report.nextStep = "先查看 TUN/VPN 客户端对失败域名的规则、DNS 和连接日志，不要据此重新登录。"
            } else {
                report.nextStep = "检查网络、DNS 和代理/VPN 设置；仅凭这些失败不能判定断网、节点失效或登录过期。"
            }
        } else if report.codexLoginStatus == "未登录" {
            report.verdict = .needsLogin
            report.conclusion = "目标站点有 HTTP 响应，但本机 Codex 显示未登录。"
            report.nextStep = "确认选中的 Codex 安装后，可点击“重新登录”。"
        } else if report.codexLoginStatus.hasPrefix("已登录") {
            report.verdict = .ok
            report.conclusion = "目标站点均有 HTTP 响应，本机 Codex 显示已登录。"
            report.nextStep = "若额度仍刷新失败，请查看刷新错误；本检测不验证实际额度接口。"
        } else {
            report.verdict = .unconfirmed
            report.conclusion = "目标站点有 HTTP 响应，但本机登录状态未确认。"
            report.nextStep = "检查选中的 Codex 安装或重新检测，不要将未知状态当作登录失效。"
        }
        return report
    }

    // MARK: - 本地代理端口 TCP 探测

    private static func tcpPortOpen(host: String, port: Int, timeout: TimeInterval = 2) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            guard (1...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
                continuation.resume(returning: false); return
            }
            let connection = NWConnection(
                host: NWEndpoint.Host(host == "[::1]" ? "::1" : host),
                port: nwPort,
                using: .tcp
            )
            let box = TcpResultBox(continuation: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume(true)
                    connection.cancel()
                case .failed, .cancelled:
                    box.resume(false)
                    connection.cancel()
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                box.resume(false)
                connection.cancel()
            }
        }
    }

    // MARK: - 端点探测

    /// Anonymous requests; skipping system proxy settings does not bypass TUN/VPN routing.
    static func probeConfiguration(direct: Bool) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        if direct { configuration.connectionProxyDictionary = [:] }
        return configuration
    }

    private static func probe(_ urlString: String, direct: Bool) async -> (Bool, String) {
        guard let url = URL(string: urlString) else { return (false, "URL 无效") }
        let session = URLSession(configuration: probeConfiguration(direct: direct))
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                return (true, "\(http.statusCode)")
            }
            return (true, "已连接")
        } catch let error as URLError {
            // 部分站点不响应 HEAD，用 GET 兜底再试一次。
            if error.code == .unsupportedURL || error.code == .badServerResponse {
                return await probeGet(url, direct: direct)
            }
            return (false, shortURLError(error))
        } catch {
            return (false, "连接失败")
        }
    }

    private static func probeGet(_ url: URL, direct: Bool) async -> (Bool, String) {
        let session = URLSession(configuration: probeConfiguration(direct: direct))
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                return (true, "\(http.statusCode)")
            }
            return (true, "已连接")
        } catch let error as URLError {
            return (false, shortURLError(error))
        } catch {
            return (false, "连接失败")
        }
    }

    private static func shortURLError(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: return "超时"
        case .notConnectedToInternet: return "无网络连接"
        case .cannotFindHost: return "DNS 解析失败"
        case .cannotConnectToHost, .networkConnectionLost: return "连接中断"
        case .secureConnectionFailed, .serverCertificateUntrusted: return "TLS 失败"
        case .userCancelledAuthentication, .appTransportSecurityRequiresSecureConnection:
            return "连接被拒绝"
        default: return "连接失败"
        }
    }

    // MARK: - Codex 登录状态（本地只读，不发起网络请求）

    private static func codexLoginStatus(binary: String?) async -> String {
        guard let binary, !binary.isEmpty,
              FileManager.default.isExecutableFile(atPath: binary)
        else {
            return "未知（未找到 Codex）"
        }
        do {
            // codex 把状态写到 stderr，stdout/stderr 合并捕获。
            let output = try await runProcess(
                path: binary,
                arguments: ["login", "status"],
                timeout: 8
            )
            return describeCodexLoginStatus(output)
        } catch {
            return "检测失败（\(error.localizedDescription)）"
        }
    }

    static func describeCodexLoginStatus(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("not logged in") { return "未登录" }
        if lower.hasPrefix("logged in using chatgpt") { return "已登录（ChatGPT）" }
        if lower.hasPrefix("logged in using an api key") || lower.hasPrefix("logged in using api key") {
            return "已登录（API Key）"
        }
        if lower.hasPrefix("logged in") { return "已登录（方式未识别）" }
        if trimmed.isEmpty { return "未知（无输出）" }
        return "未知（无法识别输出）"
    }

    private static func runProcess(
        path: String,
        arguments: [String],
        timeout: TimeInterval
    ) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            CodexProcessEnvironment.apply(to: process, executablePath: path)
            let outPipe = Pipe()
            process.standardOutput = outPipe
            // codex login status 等命令把结果写到 stderr，合并到同一管道一起读取。
            process.standardError = outPipe
            let box = ProcessResultBox(continuation: continuation)

            process.terminationHandler = { _ in
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                box.resume(.success(String(decoding: data, as: UTF8.self)))
            }

            do {
                try process.run()
            } catch {
                box.resume(.failure(error))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
        }
    }
}

/// TCP 探测结果只回调一次的线程安全包装。
private final class TcpResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<Bool, Never>

    init(continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        continuation.resume(returning: value)
    }
}

/// 进程结果只回调一次的线程安全包装（terminationHandler 为 @Sendable）。
private final class ProcessResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<String, Error>

    init(continuation: CheckedContinuation<String, Error>) {
        self.continuation = continuation
    }

    func resume(_ result: Result<String, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        continuation.resume(with: result)
    }
}

private extension EndpointProbe.Status {
    var isReachable: Bool {
        if case .reachable = self { return true }
        return false
    }
}
