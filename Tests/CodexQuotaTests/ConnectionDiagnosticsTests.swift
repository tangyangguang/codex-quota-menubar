import Foundation
import Testing
@testable import CodexQuota

@Test func codexProcessEnvironmentAddsExecutableAndCommonBinaryDirectories() throws {
    let environment = CodexProcessEnvironment.values(
        executablePath: "/Users/test/.nvm/versions/node/v22/bin/codex",
        base: ["HOME": "/Users/test", "PATH": "/usr/bin:/bin"]
    )
    let paths = try #require(environment["PATH"]?.split(separator: ":").map(String.init))
    #expect(paths.first == "/Users/test/.nvm/versions/node/v22/bin")
    #expect(paths.contains("/opt/homebrew/bin"))
    #expect(paths.contains("/usr/local/bin"))
    #expect(paths.filter { $0 == "/usr/bin" }.count == 1)
}

@Test func authenticationFailureRequiresAuthenticationDomainItself() {
    #expect(ConnectionDiagnostics.authenticationFailureKind(
        authenticationServerReachable: true
    ) == .auth)
    #expect(ConnectionDiagnostics.authenticationFailureKind(
        authenticationServerReachable: false
    ) == .network)
}

@Test func codexLoginStatusPreservesAuthenticationMethod() {
    #expect(ConnectionDiagnostics.describeCodexLoginStatus(
        "Logged in using ChatGPT"
    ) == "已登录（ChatGPT）")
    #expect(ConnectionDiagnostics.describeCodexLoginStatus(
        "Logged in using an API key"
    ) == "已登录（API Key）")
    #expect(ConnectionDiagnostics.describeCodexLoginStatus(
        "Logged in through a future provider"
    ) == "已登录（方式未识别）")
    #expect(ConnectionDiagnostics.describeCodexLoginStatus(
        "Not logged in"
    ) == "未登录")
}
