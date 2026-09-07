import Foundation
import CFNetwork
import Network

/// 一个端点的探测结果。
struct EndpointProbe: Equatable, Sendable, Identifiable {
    let name: String
    let url: String
    /// 直连（绕过代理）还是走系统代理。基线站点直连用于判断“本机有没有网”。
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
    /// 本地代理端口是否有进程监听；nil = 未检测或非本机地址。
    var portListening: Bool?
    var id: String { label }
    var value: String { "\(host):\(port)" }
}

/// 一次完整连接诊断的结果。检测过程中也会以“部分填充”的形式流式回传。
struct ConnectionReport: Equatable, Sendable {
    var proxyEntries: [ProxyEntry]
    var endpoints: [EndpointProbe]
    var codexLoginStatus: String
    var conclusion: String
    /// 结论倾向：网络问题 / 需要登录 / 其他。
    var verdict: Verdict
    /// 是否全部检测完成（false 表示仍有项目在检测中）。
    var isComplete: Bool

    enum Verdict: Equatable, Sendable {
        case testing       // 检测中
        case offline       // 本机基础网络不通
        case proxyBlocked  // 本机有网，但代理/节点无法访问目标
        case needsLogin    // 网络正常但未登录
        case ok            // 网络与登录都正常
    }
}

/// 只读诊断：分层探测网络/代理/OpenAI 可达性与 Codex 登录状态。
/// 不修改任何状态、不使用任何登录凭证，供网络面板和认证错误自动甄别共用。
///
/// 国内用户普遍依赖代理访问 OpenAI，因此诊断分层：
/// 1. 国内基线站点（百度）**直连**——判断本机基础网络；
/// 2. 国外对照站点（Google）走**系统代理**——判断代理本身能否访问国外网站；
/// 3. OpenAI 各域名走**系统代理**——判断节点能否访问 OpenAI；
/// 4. 本地代理端口 TCP 探测——判断代理客户端是否在运行；
/// 5. `codex login status`——只读本机登录态。
/// 组合即可区分：断网 / 代理客户端未开 / 节点失效 / 节点不支持 OpenAI / 未登录。
enum ConnectionDiagnostics {
    /// 走系统代理探测的站点：先放一个非 OpenAI 的国外对照（Google），再放 OpenAI。
    static let proxiedEndpoints: [(name: String, url: String)] = [
        ("Google（国外对照）", "https://www.google.com"),
        ("OpenAI 认证", "https://auth.openai.com"),
        ("OpenAI API", "https://api.openai.com"),
        ("ChatGPT", "https://chatgpt.com")
    ]
    /// 直连基线站点（国内可直连，用于判断整机网络）。
    static let baselineEndpoints: [(name: String, url: String)] = [
        ("本机网络（百度）", "https://www.baidu.com")
    ]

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
            proxyEntries: currentProxyEntries().map { var e = $0; e.portListening = nil; return e },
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
        onUpdate: @escaping @Sendable (ConnectionReport) -> Void = { _ in }
    ) async -> ConnectionReport {
        let specs = endpointSpecs()
        var probes = specs.map { EndpointProbe(name: $0.name, url: $0.url, direct: $0.direct, status: .testing) }
        var proxyEntries = currentProxyEntries()

        func publish(loginStatus: String, verdict: ConnectionReport.Verdict,
                     conclusion: String, complete: Bool) {
            onUpdate(ConnectionReport(
                proxyEntries: proxyEntries,
                endpoints: probes,
                codexLoginStatus: loginStatus,
                conclusion: conclusion,
                verdict: verdict,
                isComplete: complete
            ))
        }

        publish(loginStatus: "检测中…", verdict: .testing,
                conclusion: "正在检测网络与代理…", complete: false)

        // 端点探测（并发，逐项回传）。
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
                probes[index].status = ok ? .reachable(text) : .unreachable(text)
                publish(loginStatus: "检测中…", verdict: .testing,
                        conclusion: "正在检测网络与代理…", complete: false)
            }
        }

        // 本地代理端口探测（并发）。
        for index in proxyEntries.indices {
            let entry = proxyEntries[index]
            let listening = await tcpPortOpen(host: entry.host, port: entry.port)
            proxyEntries[index].portListening = listening
        }
        publish(loginStatus: "检测中…", verdict: .testing,
                conclusion: "正在检查登录状态…", complete: false)

        func reachable(_ url: String) -> Bool {
            probes.first { $0.url == url }?.status.isReachable ?? false
        }
        let baselineOK = baselineEndpoints.allSatisfy { reachable($0.url) }
        let googleOK = reachable("https://www.google.com")
        let authOK = reachable("https://auth.openai.com")
        let apiOK = reachable("https://api.openai.com")
        let anyProxyPortDown = proxyEntries.contains { $0.portListening == false }
        let anyProxiedEndpointOK = googleOK || authOK || apiOK

        let loginStatus = await codexLoginStatus(binary: codexBinary)
        let notLoggedIn = loginStatus == "未登录"

        let verdict: ConnectionReport.Verdict
        let conclusion: String
        if !baselineOK && !anyProxiedEndpointOK {
            verdict = .offline
            conclusion = "基础站点与代理站点均不可达。请检查 Wi‑Fi、网线或本机网络设置。"
        } else if !proxyEntries.isEmpty && anyProxyPortDown && !anyProxiedEndpointOK {
            verdict = .proxyBlocked
            conclusion = "已配置系统代理，但本地代理端口没有程序监听——代理客户端（Clash/Surge 等）可能没有运行。请启动代理客户端后重试。"
        } else if !googleOK && !authOK && !apiOK {
            verdict = .proxyBlocked
            conclusion = "基础网络可用，但代理站点均不可达。节点可能失效或代理未生效，请切换节点或检查代理。"
        } else if !authOK && !apiOK {
            verdict = .proxyBlocked
            conclusion = "能访问 Google 等国外网站，但无法访问 OpenAI。当前节点可能不支持 OpenAI 或被限制，请换用支持 OpenAI 的节点，不需要重新登录。"
        } else if !authOK {
            verdict = .proxyBlocked
            conclusion = "OpenAI API 可达但认证服务（auth.openai.com）不可达，多为节点限制了认证域名，请切换节点后重试。"
        } else if notLoggedIn {
            verdict = .needsLogin
            conclusion = "网络正常，但 Codex 当前未登录。请点“重新登录”，在浏览器完成授权。"
        } else {
            verdict = .ok
            conclusion = "网络与登录状态均正常。若仍刷新失败，错误可能来自 OpenAI 服务端或 Codex 本身，请复制原始错误信息进一步排查。"
        }

        let final = ConnectionReport(
            proxyEntries: proxyEntries,
            endpoints: probes,
            codexLoginStatus: loginStatus,
            conclusion: conclusion,
            verdict: verdict,
            isComplete: true
        )
        onUpdate(final)
        return final
    }

    private static func endpointSpecs() -> [(name: String, url: String, direct: Bool)] {
        baselineEndpoints.map { ($0.name, $0.url, true) }
            + proxiedEndpoints.map { ($0.name, $0.url, false) }
    }

    // MARK: - 系统代理

    /// 读取系统代理配置，按协议拆成结构化条目（同步、即时，检测开始前即可显示）。
    private static func currentProxyEntries() -> [ProxyEntry] {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let settings = raw as? [String: Any] else {
            return []
        }
        var entries: [ProxyEntry] = []
        func add(_ label: String, _ hostKey: String, _ portKey: String) {
            if let host = settings[hostKey] as? String,
               let port = settings[portKey] as? Int,
               !host.isEmpty {
                entries.append(ProxyEntry(label: label, host: host, port: port, portListening: nil))
            }
        }
        add("HTTP", "HTTPProxy", "HTTPPort")
        add("HTTPS", "HTTPSProxy", "HTTPSPort")
        add("SOCKS", "SOCKSProxy", "SOCKSPort")
        return entries
    }

    // MARK: - 本地代理端口 TCP 探测

    private static func tcpPortOpen(host: String, port: Int, timeout: TimeInterval = 2) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
                continuation.resume(returning: false); return
            }
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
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

    /// direct=true 时绕过代理直连（用于基线）；false 时遵守系统代理。
    private static func probe(_ urlString: String, direct: Bool) async -> (Bool, String) {
        guard let url = URL(string: urlString) else { return (false, "URL 无效") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false
        if direct {
            // 空代理字典 = 显式直连，不经过系统代理。
            configuration.connectionProxyDictionary = [:]
        }
        let session = URLSession(configuration: configuration)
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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        if direct { configuration.connectionProxyDictionary = [:] }
        let session = URLSession(configuration: configuration)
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
        if lower.contains("not logged in") { return "未登录" }
        if lower.contains("logged in using chatgpt") { return "已登录（ChatGPT）" }
        if lower.contains("logged in using an api key") || lower.contains("logged in using api key") {
            return "已登录（API Key）"
        }
        if lower.contains("logged in") { return "已登录（方式未识别）" }
        if trimmed.isEmpty { return "未知（无输出）" }
        let firstLine = trimmed.split(separator: "\n").first.map(String.init) ?? trimmed
        return "未知（\(firstLine)）"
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
