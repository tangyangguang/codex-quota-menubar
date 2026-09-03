import Foundation
import CFNetwork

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
    let label: String   // HTTP / HTTPS / SOCKS
    let value: String   // host:port
    var id: String { label }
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
        case proxyBlocked  // 本机有网，但代理无法访问 OpenAI
        case needsLogin    // 网络正常但未登录
        case ok            // 网络与登录都正常
    }
}

/// 只读诊断：分层探测网络/代理/OpenAI 可达性与 Codex 登录状态。
/// 不修改任何状态，供错误详情弹窗和认证错误自动甄别共用。
///
/// 国内用户普遍依赖代理访问 OpenAI，因此诊断分两层：
/// 1. 国内基线站点**直连**（绕过代理）——判断本机基础网络是否正常；
/// 2. OpenAI 各域名走**系统代理**——判断代理/节点能否访问 OpenAI。
/// 两者组合即可区分：断网 / 代理未开或节点失效 / 仅认证域名受限 / 真的需要登录。
enum ConnectionDiagnostics {
    /// 走系统代理探测的 OpenAI 端点。
    static let proxiedEndpoints: [(name: String, url: String)] = [
        ("OpenAI 认证", "https://auth.openai.com"),
        ("OpenAI API", "https://api.openai.com"),
        ("ChatGPT", "https://chatgpt.com")
    ]
    /// 直连基线站点（国内可直连，用于判断整机网络）。
    static let baselineEndpoints: [(name: String, url: String)] = [
        ("本机网络（百度）", "https://www.baidu.com")
    ]

    /// 认证/API 任一可达即认为 OpenAI 侧网络正常；两者都不可达判定为网络问题。
    /// 供认证错误出现时自动甄别（不跑完整诊断，快速判断）。
    static func authServerReachable() async -> Bool {
        async let auth = probe("https://auth.openai.com", direct: false)
        async let api = probe("https://api.openai.com", direct: false)
        return await [auth, api].contains { $0.0 }
    }


    /// 检测开始前的骨架报告：结构完整、所有项目为检测中，供 UI 立即渲染。
    static func skeletonReport() -> ConnectionReport {
        let specs: [(name: String, url: String, direct: Bool)] =
            baselineEndpoints.map { ($0.name, $0.url, true) } +
            proxiedEndpoints.map { ($0.name, $0.url, false) }
        return ConnectionReport(
            proxyEntries: currentProxyEntries(),
            endpoints: specs.map { EndpointProbe(name: $0.name, url: $0.url, direct: $0.direct, status: .testing) },
            codexLoginStatus: "检测中…",
            conclusion: "正在检测网络与代理…",
            verdict: .testing,
            isComplete: false
        )
    }

    /// 完整诊断：代理信息 + 分层端点探测 + codex 登录状态 + 结论。
    /// 每完成一个项目就通过 onUpdate 回传一次部分报告，UI 可逐项填充。
    static func runFullReport(
        codexBinary: String?,
        onUpdate: @escaping @Sendable (ConnectionReport) -> Void = { _ in }
    ) async -> ConnectionReport {
        let specs: [(name: String, url: String, direct: Bool)] =
            baselineEndpoints.map { ($0.name, $0.url, true) } +
            proxiedEndpoints.map { ($0.name, $0.url, false) }

        var probes = specs.map {
            EndpointProbe(name: $0.name, url: $0.url, direct: $0.direct, status: .testing)
        }
        let proxyEntries = currentProxyEntries()

        func publish(loginStatus: String, complete: Bool, verdict: ConnectionReport.Verdict, conclusion: String) {
            onUpdate(ConnectionReport(
                proxyEntries: proxyEntries,
                endpoints: probes,
                codexLoginStatus: loginStatus,
                conclusion: conclusion,
                verdict: verdict,
                isComplete: complete
            ))
        }

        publish(loginStatus: "检测中…", complete: false, verdict: .testing,
                conclusion: "正在检测网络与代理…")

        await withTaskGroup(of: (Int, Bool, String).self) { group in
            for (index, spec) in specs.enumerated() {
                group.addTask {
                    let start = Date()
                    let (ok, detail) = await probe(spec.url, direct: spec.direct)
                    let elapsed = Date().timeIntervalSince(start)
                    let text = ok
                        ? "HTTP \(detail) · \(String(format: "%.1f", elapsed))s"
                        : detail
                    return (index, ok, text)
                }
            }
            for await (index, ok, text) in group {
                probes[index].status = ok ? .reachable(text) : .unreachable(text)
                publish(loginStatus: "检测中…", complete: false, verdict: .testing,
                        conclusion: "正在检测网络与代理…")
            }
        }

        func reachable(_ url: String) -> Bool {
            probes.first { $0.url == url }?.status.isReachable ?? false
        }
        let baselineOK = baselineEndpoints.allSatisfy { reachable($0.url) }
        let authOK = reachable("https://auth.openai.com")
        let apiOK = reachable("https://api.openai.com")

        let loginStatus = await codexLoginStatus(binary: codexBinary)
        publish(loginStatus: loginStatus, complete: false, verdict: .testing,
                conclusion: "正在汇总检测结果…")

        let notLoggedIn = loginStatus == "未登录"
        let verdict: ConnectionReport.Verdict
        let conclusion: String
        if !baselineOK {
            verdict = .offline
            conclusion = "本机基础网络不通（国内站点也无法访问）。请检查 Wi‑Fi/网线或本机网络设置，这不是代理或登录的问题。"
        } else if !authOK && !apiOK {
            verdict = .proxyBlocked
            conclusion = "本机网络正常，但无法访问 OpenAI。通常是代理未开启、节点失效或规则未覆盖 OpenAI。请开启代理或切换节点后重试，不需要重新登录。"
        } else if !authOK {
            verdict = .proxyBlocked
            conclusion = "OpenAI API 可达但认证服务（auth.openai.com）不可达，多为代理节点限制了认证域名。请切换节点后重试，暂不需要重新登录。"
        } else if notLoggedIn {
            verdict = .needsLogin
            conclusion = "网络正常，但 Codex 当前未登录。请点“重新登录”，在浏览器完成授权。"
        } else {
            verdict = .ok
            conclusion = "网络与登录状态均正常，错误可能来自 OpenAI 服务端或 Codex 本身，请复制原始错误信息进一步排查。"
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

    // MARK: - 代理信息

    /// 读取系统代理配置，按协议拆成结构化条目（同步、即时，检测开始前即可显示）。
    private static func currentProxyEntries() -> [ProxyEntry] {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let settings = raw as? [String: Any] else {
            return []
        }
        var entries: [ProxyEntry] = []
        if let host = settings["HTTPProxy"] as? String, let port = settings["HTTPPort"] {
            entries.append(ProxyEntry(label: "HTTP", value: "\(host):\(port)"))
        }
        if let host = settings["HTTPSProxy"] as? String, let port = settings["HTTPSPort"] {
            entries.append(ProxyEntry(label: "HTTPS", value: "\(host):\(port)"))
        }
        if let host = settings["SOCKSProxy"] as? String, let port = settings["SOCKSPort"] {
            entries.append(ProxyEntry(label: "SOCKS", value: "\(host):\(port)"))
        }
        return entries
    }

    // MARK: - 端点探测

    /// direct=true 时绕过代理直连（用于基线）；false 时遵守系统代理（OpenAI 域名）。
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

    // MARK: - Codex 登录状态

    private static func codexLoginStatus(binary: String?) async -> String {
        guard let binary, !binary.isEmpty,
              FileManager.default.isExecutableFile(atPath: binary)
        else {
            return "未知（未找到 Codex）"
        }
        do {
            let output = try await runProcess(
                path: binary,
                arguments: ["login", "status"],
                timeout: 8
            )
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().contains("not logged in") {
                return "未登录"
            }
            if trimmed.isEmpty {
                return "未知"
            }
            let firstLine = trimmed.split(separator: "\n").first.map(String.init) ?? trimmed
            return "已登录（\(firstLine)）"
        } catch {
            return "无法执行 codex login status"
        }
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
            let outPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = Pipe()
            let box = ProcessResultBox(continuation: continuation)

            process.terminationHandler = { proc in
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                box.resume(.success(String(decoding: data, as: UTF8.self)))
                _ = proc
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
