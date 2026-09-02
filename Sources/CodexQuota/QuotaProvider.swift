import Foundation

struct QuotaProvider: Sendable {
    /// 锁定"首次成功的安装"用的 UserDefaults key。
    /// 锁定后，后续自动模式优先使用该安装，避免多账号场景下定时器在账号间横跳。
    static let lockedInstallationDefaultsKey = "lockedSuccessfulInstallation"

    /// `preferredExecutable` 非空时只读取用户明确选择的安装，绝不静默切换到另一个账号。
    /// `refreshToken` 为 true 时要求 app-server 先用 refresh token 刷新登录态
    /// （账号报告 requiresOpenaiAuth 时的一键修复）；定时刷新保持 false 避免刷新风暴。
    func fetch(preferredExecutable: String? = nil, refreshToken: Bool = false) async throws -> QuotaSnapshot {
        if let preferredExecutable {
            guard FileManager.default.isExecutableFile(atPath: preferredExecutable) else {
                throw QuotaError.selectedBinaryUnavailable(preferredExecutable)
            }
            return try await runAppServer(
                installation: Self.installation(for: preferredExecutable),
                refreshToken: refreshToken
            )
        }

        // 不再静默回退到 sessionLog：30 秒定时器里悄悄把 3% 替换成几小时前的 26%，
        // 用户在菜单栏完全感受不到变化。宁可让面板显示错误，也不要用陈旧数据误导。
        return try await fetchFromAppServer(refreshToken: refreshToken)
    }

    /// 引导路径：app-server 不可用时，回退到本地会话最后一次写入的 rate_limits。
    /// 仅供首次启动 / 设置页诊断使用，不进入定时刷新循环。
    func fetchFromLocalFallback() throws -> QuotaSnapshot {
        guard let local = try? fetchFromSessionLogs() else {
            throw QuotaError.noLocalSnapshot
        }
        return local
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

    private func fetchFromAppServer(refreshToken: Bool = false) async throws -> QuotaSnapshot {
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
                let snapshot = try await runAppServer(
                    installation: installation,
                    refreshToken: refreshToken
                )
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
        let paths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex"
        ]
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
        } else {
            displayName = "Codex CLI（~/.local）"
        }
        return CodexInstallation(
            path: path,
            displayName: displayName,
            accountEmail: nil,
            planType: nil
        )
    }

    private func runAppServer(
        installation: CodexInstallation,
        refreshToken: Bool = false
    ) async throws -> QuotaSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            let operation = AppServerOperation(
                installation: installation,
                refreshToken: refreshToken,
                continuation: continuation
            )
            operation.start()
        }
    }

    private func fetchFromSessionLogs() throws -> QuotaSnapshot {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw QuotaError.noLocalSnapshot
        }

        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        var files: [(URL, Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified >= cutoff
            else { continue }
            files.append((url, modified))
        }
        files.sort { $0.1 > $1.1 }

        var newest: QuotaSnapshot?
        // 只看最近修改的少量文件，且每个只读尾部少量字节，
        // 避免在大会话目录（可能数 GB）上产生磁盘 IO 风暴。
        for (url, _) in files.prefix(40) {
            guard let data = tail(of: url, maximumBytes: 256_000) else { continue }
            for line in data.split(separator: 0x0A).reversed() {
                guard line.contains(Data(#""rate_limits""#.utf8)),
                      let snapshot = QuotaParser.logSnapshot(from: Data(line))
                else { continue }
                if newest == nil || snapshot.observedAt > newest!.observedAt {
                    newest = snapshot
                }
                break
            }
        }
        guard let newest else {
            throw QuotaError.noLocalSnapshot
        }
        return newest
    }

    private func tail(of url: URL, maximumBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let offset = size > UInt64(maximumBytes) ? size - UInt64(maximumBytes) : 0
        try? handle.seek(toOffset: offset)
        return try? handle.readToEnd()
    }
}

private final class AppServerOperation: @unchecked Sendable {
    private let installation: CodexInstallation
    private let refreshToken: Bool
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

    init(
        installation: CodexInstallation,
        refreshToken: Bool,
        continuation: CheckedContinuation<QuotaSnapshot, Error>
    ) {
        self.installation = installation
        self.refreshToken = refreshToken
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
                #"{"method":"account/read","id":2,"params":{"refreshToken":\#(refreshToken)}}"#,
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
