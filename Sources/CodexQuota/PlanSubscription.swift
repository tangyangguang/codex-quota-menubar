import Foundation

struct PlanSubscription: Equatable, Sendable {
    let accountID: String
    let activeUntil: Date
    /// 服务端 RFC3339 时间包含的小数秒位数；0 表示精确到秒。
    let fractionalSecondDigits: Int
    let observedAt: Date
}

enum PlanSubscriptionError: LocalizedError, Equatable {
    case credentialsUnavailable
    case accountMismatch
    case invalidEndpoint
    case invalidResponse
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .credentialsUnavailable: return "未找到可用的 Codex 登录凭证"
        case .accountMismatch: return "当前 Codex 登录凭证与额度账号不一致"
        case .invalidEndpoint: return "套餐接口地址无效"
        case .invalidResponse: return "套餐接口响应无法解析"
        case .httpStatus(let code): return "套餐接口请求失败（HTTP \(code)）"
        }
    }
}

protocol PlanSubscriptionProviding: Sendable {
    /// 2xx 响应没有 active_until 时返回 nil；传输、鉴权和格式错误抛出异常。
    func fetch(accountID: String) async throws -> PlanSubscription?
}

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct PlanSubscriptionProvider: PlanSubscriptionProviding, @unchecked Sendable {
    private struct AuthFile: Decodable {
        struct Tokens: Decodable {
            let accessToken: String?
            let accountID: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case accountID = "account_id"
            }
        }
        let tokens: Tokens?
    }

    private let session: URLSession
    private let authFileURL: URL

    init(
        session: URLSession = PlanSubscriptionProvider.makeSession(),
        authFileURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json")
    ) {
        self.session = session
        self.authFileURL = authFileURL
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: configuration, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
    }

    func fetch(accountID: String) async throws -> PlanSubscription? {
        let authData: Data
        do {
            authData = try Data(contentsOf: authFileURL, options: .uncached)
        } catch {
            throw PlanSubscriptionError.credentialsUnavailable
        }
        guard let auth = try? JSONDecoder().decode(AuthFile.self, from: authData),
              let token = auth.tokens?.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty,
              let credentialAccountID = auth.tokens?.accountID,
              !credentialAccountID.isEmpty
        else {
            throw PlanSubscriptionError.credentialsUnavailable
        }
        guard credentialAccountID == accountID else {
            throw PlanSubscriptionError.accountMismatch
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "chatgpt.com"
        components.path = "/backend-api/subscriptions"
        components.queryItems = [URLQueryItem(name: "account_id", value: accountID)]
        guard let url = components.url,
              url.scheme == "https",
              url.host == "chatgpt.com"
        else {
            throw PlanSubscriptionError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        request.setValue("https://chatgpt.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PlanSubscriptionError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PlanSubscriptionError.httpStatus(http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlanSubscriptionError.invalidResponse
        }
        guard let raw = object["active_until"] as? String, !raw.isEmpty else {
            return nil
        }
        guard let date = ISO8601DateParsing.parse(raw) else {
            throw PlanSubscriptionError.invalidResponse
        }
        return PlanSubscription(
            accountID: accountID,
            activeUntil: date,
            fractionalSecondDigits: Self.fractionalSecondDigits(in: raw),
            observedAt: Date()
        )
    }

    private static func fractionalSecondDigits(in value: String) -> Int {
        guard let dot = value.firstIndex(of: ".") else { return 0 }
        let suffix = value[value.index(after: dot)...]
        return min(9, suffix.prefix(while: \Character.isNumber).count)
    }
}
