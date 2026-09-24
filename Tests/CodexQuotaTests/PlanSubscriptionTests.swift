import Foundation
import Testing
@testable import CodexQuota

private final class SubscriptionURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let result = try handler(request)
            client?.urlProtocol(self, didReceive: result.0, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result.1)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func subscriptionFixture(
    accountID: String = "account-123",
    token: String = "secret-test-token"
) throws -> (PlanSubscriptionProvider, URL) {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("CodexQuotaSubscriptionTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let authURL = directory.appendingPathComponent("auth.json")
    try Data("{\"tokens\":{\"access_token\":\"\(token)\",\"account_id\":\"\(accountID)\"}}".utf8)
        .write(to: authURL)

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SubscriptionURLProtocol.self]
    return (
        PlanSubscriptionProvider(session: URLSession(configuration: configuration), authFileURL: authURL),
        directory
    )
}

@Suite(.serialized)
struct PlanSubscriptionTests {
    @Test func usesMatchingAccountAndParsesExactSeconds() async throws {
        let (provider, directory) = try subscriptionFixture()
        defer {
            SubscriptionURLProtocol.handler = nil
            try? FileManager.default.removeItem(at: directory)
        }
        SubscriptionURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.scheme == "https")
            #expect(url.host == "chatgpt.com")
            #expect(url.path == "/backend-api/subscriptions")
            #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "account_id" })?.value == "account-123")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-test-token")
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil
            ))
            return (response, Data(#"{"active_until":"2026-09-24T13:49:22Z"}"#.utf8))
        }

        let value = try #require(try await provider.fetch(accountID: "account-123"))
        #expect(value.accountID == "account-123")
        #expect(value.activeUntil == ISO8601DateFormatter().date(from: "2026-09-24T13:49:22Z"))
        #expect(value.fractionalSecondDigits == 0)
    }

    @Test func rejectsCredentialAccountMismatchWithoutRequest() async throws {
        let (provider, directory) = try subscriptionFixture(accountID: "other-account")
        defer {
            SubscriptionURLProtocol.handler = nil
            try? FileManager.default.removeItem(at: directory)
        }
        SubscriptionURLProtocol.handler = { _ in
            Issue.record("账号不匹配时不应发送网络请求")
            throw PlanSubscriptionError.invalidResponse
        }

        do {
            _ = try await provider.fetch(accountID: "account-123")
            Issue.record("预期账号不匹配错误")
        } catch let error as PlanSubscriptionError {
            #expect(error == .accountMismatch)
            #expect(!error.localizedDescription.contains("secret-test-token"))
        }
    }

    @Test func treatsMissingActiveUntilAsKnownAbsence() async throws {
        let (provider, directory) = try subscriptionFixture()
        defer {
            SubscriptionURLProtocol.handler = nil
            try? FileManager.default.removeItem(at: directory)
        }
        SubscriptionURLProtocol.handler = { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil
            ))
            return (response, Data(#"{"plan_type":"pro"}"#.utf8))
        }
        #expect(try await provider.fetch(accountID: "account-123") == nil)
    }
}
