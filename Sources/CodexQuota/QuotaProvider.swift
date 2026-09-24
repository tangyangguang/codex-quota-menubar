import Foundation

protocol QuotaProviding: Sendable {
    func fetch(preferredExecutable: String?) async throws -> QuotaSnapshot
    func inspectInstallations() async -> [CodexInstallation]
}

/// Finder/登录项启动的 GUI 应用通常没有 shell 配置里的 Homebrew、nvm PATH。
/// Codex 的 npm 安装入口使用 `#!/usr/bin/env node`，因此所有 Codex 子进程统一补齐可执行文件
/// 所在目录和常见本地 bin 目录，避免脚本存在却因找不到 Node 而启动失败。
enum CodexProcessEnvironment {
    static func values(
        executablePath: String,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment = base
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let executableDirectory = URL(fileURLWithPath: executablePath)
            .deletingLastPathComponent().path
        let additions = [
            executableDirectory,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.volta/bin",
            "\(home)/.asdf/shims",
            "\(home)/.local/share/mise/shims"
        ]
        let existing = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":")
            .map(String.init)
        var seen = Set<String>()
        environment["PATH"] = (additions + existing)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ":")
        return environment
    }

    static func apply(to process: Process, executablePath: String) {
        process.environment = values(executablePath: executablePath)
    }
}

struct QuotaProvider: QuotaProviding, Sendable {
    /// 锁定"首次成功的安装"用的 UserDefaults key。
    /// 锁定后，后续自动模式优先使用该安装，避免多账号场景下定时器在账号间横跳。
    static let lockedInstallationDefaultsKey = "lockedSuccessfulInstallation"

    /// `preferredExecutable` 非空时只读取用户明确选择的安装，绝不静默切换到另一个账号。
    func fetch(preferredExecutable: String? = nil) async throws -> QuotaSnapshot {
        if let preferredExecutable {
            guard FileManager.default.isExecutableFile(atPath: preferredExecutable) else {
                throw QuotaError.selectedBinaryUnavailable(preferredExecutable)
            }
            return try await runAppServer(installation: Self.installation(for: preferredExecutable))
        }

        // 不再静默回退到 sessionLog：30 秒定时器里悄悄把 3% 替换成几小时前的 26%，
        // 用户在菜单栏完全感受不到变化。宁可让面板显示错误，也不要用陈旧数据误导。
        return try await fetchFromAppServer()
    }

    /// 设置页按需读取所有安装的账号信息；不影响 30 秒刷新策略。
    func inspectInstallations() async -> [CodexInstallation] {
        let candidates = Self.availableInstallations()
        return await withTaskGroup(of: CodexInstallation.self) { group in
            for installation in candidates {
                group.addTask {
                    guard let snapshot = try? await runAppServer(installation: installation),
                          let inspected = snapshot.installation
                    else {
                        var unavailable = installation
                        unavailable.inspectionFailed = true
                        return unavailable
                    }
                    return inspected
                }
            }
            var inspected: [CodexInstallation] = []
            for await installation in group {
                inspected.append(installation)
            }
            return candidates.compactMap { candidate in
                inspected.first { $0.id == candidate.id }
            }
        }
    }

    private func fetchFromAppServer() async throws -> QuotaSnapshot {
        let candidates = Self.availableInstallations()
        guard !candidates.isEmpty else {
            throw QuotaError.noCodexBinary
        }

        // 自动模式下，按文件存在顺序逐个尝试。
        // 关键改动：锁定第一次成功的安装，下一轮仍优先用它；只有它失败时才回退。
        // 这样能避免在多账号场景下，30 秒定时器在两个账号之间反复横跳、
        // 把数字在 3% 和 26% 之间抖动的问题。
        let lockedPath = UserDefaults.standard.string(
            forKey: Self.lockedInstallationDefaultsKey
        )
        // 锁定的安装排第一，其余保持 candidates 的原始顺序。
        // 用分区拼接而不是 sorted：sorted 不保证稳定，比较器对非锁定元素
        // 双向返回 false 时依赖稳定性，语义上不可靠。
        let locked = candidates.filter { $0.path == lockedPath }
        let rest = candidates.filter { $0.path != lockedPath }
        let ordered = locked + rest

        var firstError: Error?
        for installation in ordered {
            do {
                let snapshot = try await runAppServer(installation: installation)
                UserDefaults.standard.set(
                    installation.path,
                    forKey: Self.lockedInstallationDefaultsKey
                )
                return snapshot
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        // 全部失败时清除锁，避免 lock 卡在一个已损坏的二进制上永远不切。
        UserDefaults.standard.removeObject(forKey: Self.lockedInstallationDefaultsKey)
        throw firstError ?? QuotaError.noCodexBinary
    }

    static func availableInstallations() -> [CodexInstallation] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var paths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
            "\(home)/.volta/bin/codex",
            "\(home)/.asdf/shims/codex",
            "\(home)/.local/share/mise/shims/codex"
        ]
        // 终端启动时也接纳 PATH 中的安装；Finder 环境缺少这些目录时，上面的固定候选兜底。
        paths.append(contentsOf: (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/codex" })
        // nvm 的版本目录无法预先写死，扫描已安装版本的 bin 目录即可，不读取任何账号数据。
        let nvmVersions = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmVersions) {
            paths.append(contentsOf: versions.sorted(by: >).map { "\(nvmVersions)/\($0)/bin/codex" })
        }
        var seen = Set<String>()
        return paths.compactMap { path in
            guard seen.insert(path).inserted,
                  FileManager.default.isExecutableFile(atPath: path)
            else { return nil }
            return installation(for: path)
        }
    }

    private static func installation(for path: String) -> CodexInstallation {
        let displayName: String
        if path.contains("ChatGPT.app/Contents/Resources") {
            displayName = path.hasPrefix("/Applications/") ? "ChatGPT 桌面版" : "用户目录的 ChatGPT"
        } else if path.hasPrefix("/opt/homebrew/") {
            displayName = "Codex CLI（Homebrew）"
        } else if path.hasPrefix("/usr/local/") {
            displayName = "Codex CLI（/usr/local）"
        } else if path.contains("/.volta/") {
            displayName = "Codex CLI（Volta）"
        } else if path.contains("/.nvm/") {
            displayName = "Codex CLI（nvm）"
        } else if path.contains("/.asdf/") {
            displayName = "Codex CLI（asdf）"
        } else if path.contains("/mise/") {
            displayName = "Codex CLI（mise）"
        } else if path.contains("/.local/") {
            displayName = "Codex CLI（~/.local）"
        } else {
            displayName = "Codex CLI"
        }
        return CodexInstallation(
            path: path,
            displayName: displayName,
            accountEmail: nil,
            planType: nil
        )
    }

    private func runAppServer(installation: CodexInstallation) async throws -> QuotaSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            let operation = AppServerOperation(installation: installation, continuation: continuation)
            operation.start()
        }
    }

}

private final class AppServerOperation: @unchecked Sendable {
    private let installation: CodexInstallation
    private let continuation: CheckedContinuation<QuotaSnapshot, Error>
    private let lock = NSLock()
    private var finished = false
    private var buffer = Data()
    private var process: Process?
    /// 子进程 stderr 尾部（上限 4KB），失败时附到错误信息里帮助诊断。
    private var stderrBuffer = Data()
    private var accountResponseReceived = false
    private var accountInfo: CodexAccountInfo?
    private var rateLimitResponse: Data?
    // The pipe callbacks intentionally capture weakly. Retain the operation
    // itself until a response, process exit, or timeout completes it.
    private var keepAlive: AppServerOperation?

    init(installation: CodexInstallation, continuation: CheckedContinuation<QuotaSnapshot, Error>) {
        self.installation = installation
        self.continuation = continuation
    }

    func start() {
        keepAlive = self
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        self.process = process

        process.executableURL = URL(fileURLWithPath: installation.path)
        process.arguments = ["app-server", "--stdio"]
        CodexProcessEnvironment.apply(to: process, executablePath: installation.path)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consume(data)
        }
        // 必须持续排空 stderr，否则异常版本大量输出时可能填满管道并卡住子进程；
        // 同时保留尾部内容，失败时给用户一个可诊断的原因，而不是只有“进程退出（1）”。
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.appendStderr(data)
        }
        process.terminationHandler = { [weak self] process in
            self?.finishIfNeeded(.failure(
                QuotaError.appServer("进程退出（\(process.terminationStatus)）")
            ))
        }

        do {
            try process.run()
            let requests = [
                #"{"method":"initialize","id":1,"params":{"clientInfo":{"name":"codex_quota_menubar","title":"Codex 额度","version":"1.0.0"}}}"#,
                #"{"method":"initialized"}"#,
                #"{"method":"account/read","id":2,"params":{"refreshToken":false}}"#,
                #"{"method":"account/rateLimits/read","id":3,"params":{}}"#
            ].joined(separator: "\n") + "\n"
            try input.fileHandleForWriting.write(contentsOf: Data(requests.utf8))
        } catch {
            finishIfNeeded(.failure(QuotaError.appServer(error.localizedDescription)))
            return
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.finishIfNeeded(.failure(QuotaError.appServer("请求超时")))
        }
    }

    /// 强制终止子进程，并在短暂宽限后确保它已退出（terminate 未生效则 SIGKILL 兑底）。
    private func appendStderr(_ data: Data) {
        lock.lock()
        stderrBuffer.append(data)
        let limit = 4_096
        if stderrBuffer.count > limit {
            stderrBuffer.removeFirst(stderrBuffer.count - limit)
        }
        lock.unlock()
    }

    /// 从 stderr 尾部提取一行可读摘要，拼进失败原因。
    private func decoratedFailure(_ result: Result<QuotaSnapshot, Error>) -> Result<QuotaSnapshot, Error> {
        guard case .failure(let error) = result else { return result }
        lock.lock()
        let tail = String(decoding: stderrBuffer, as: UTF8.self)
        lock.unlock()
        let trimmed = tail
            .split(whereSeparator: { $0.isNewline })
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return result }
        let suffix = String(trimmed.suffix(200))
        if let quotaError = error as? QuotaError {
            switch quotaError {
            case .appServer(let message):
                return .failure(QuotaError.appServer("\(message)（codex：\(suffix)）"))
            default:
                return .failure(QuotaError.appServer("\(quotaError.errorDescription ?? "读取失败")（codex：\(suffix)）"))
            }
        }
        return .failure(QuotaError.appServer("\(error.localizedDescription)（codex：\(suffix)）"))
    }

    private func forceTerminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        // @Sendable 闭包不捕获 class 引用，避免 Sendable 警告及潜在 race。
        // 仅携带 pid 整数，进程是否仍在跑，调用 kill 的 errno 判断。
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    private func consume(_ data: Data) {
        lock.lock()
        buffer.append(data)
        let chunks = buffer.split(separator: 0x0A, omittingEmptySubsequences: true)
        let endsWithNewline = buffer.last == 0x0A
        let completeCount = endsWithNewline ? chunks.count : max(0, chunks.count - 1)
        var complete: [Data] = []
        for index in 0..<completeCount {
            complete.append(Data(chunks[index]))
        }
        if endsWithNewline {
            buffer.removeAll(keepingCapacity: true)
        } else if let last = chunks.last {
            buffer = Data(last)
        }
        lock.unlock()

        for line in complete {
            guard
                let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let id = (object["id"] as? NSNumber)?.intValue
            else { continue }

            switch id {
            case 2:
                recordAccountResponse(QuotaParser.accountInfo(from: line))
            case 3:
                recordRateLimitResponse(line)
            default:
                continue
            }
        }
    }

    private func recordAccountResponse(_ info: CodexAccountInfo?) {
        lock.lock()
        accountResponseReceived = true
        accountInfo = info
        let ready = rateLimitResponse
        lock.unlock()
        if let ready { finishResponse(rateLimitData: ready) }
    }

    private func recordRateLimitResponse(_ data: Data) {
        lock.lock()
        rateLimitResponse = data
        let accountReady = accountResponseReceived
        lock.unlock()
        if accountReady { finishResponse(rateLimitData: data) }
    }

    private func finishResponse(rateLimitData: Data) {
        var identifiedInstallation = installation
        lock.lock()
        let info = accountInfo
        lock.unlock()
        identifiedInstallation.accountEmail = info?.email
        identifiedInstallation.planType = info?.planType
        identifiedInstallation.accountType = info?.accountType
        identifiedInstallation.chatgptAccountID = info?.chatgptAccountID
        identifiedInstallation.credentialSource = info?.credentialSource
        identifiedInstallation.requiresOpenaiAuth = info?.requiresOpenaiAuth ?? false

        do {
            let snapshot = try QuotaParser.appServerSnapshot(
                from: rateLimitData,
                installation: identifiedInstallation
            )
            finishIfNeeded(.success(snapshot))
        } catch {
            finishIfNeeded(.failure(error))
        }
    }

    private func finishIfNeeded(_ result: Result<QuotaSnapshot, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        // 在锁内取走 process 引用，后续清理在锁外进行，
        // 避免在 readabilityHandler 子线程上跨锁调 Apple API。
        let processToCleanup = process
        lock.unlock()

        if let stdout = processToCleanup?.standardOutput as? Pipe {
            stdout.fileHandleForReading.readabilityHandler = nil
        }
        if let stderr = processToCleanup?.standardError as? Pipe {
            stderr.fileHandleForReading.readabilityHandler = nil
        }
        if let processToCleanup, processToCleanup.isRunning {
            forceTerminate(processToCleanup)
        }
        continuation.resume(with: decoratedFailure(result))
        keepAlive = nil
    }
}
