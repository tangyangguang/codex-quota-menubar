import Testing
@testable import CodexQuota

@Test func appVersionInfoFormatsInjectedBuildIdentity() {
    let info = AppVersionInfo(infoDictionary: [
        "CFBundleShortVersionString": "1.1.0",
        "CFBundleVersion": "2",
        "CodexGitRevision": "1234567890abcdef",
        "CodexBuildDate": "2026-09-07T08:00:00Z"
    ])

    #expect(info.versionText == "v1.1.0（构建 2）")
    #expect(info.revisionText == "1234567890ab")
    #expect(info.buildDate == "2026-09-07T08:00:00Z")
}

@Test func appVersionInfoHandlesUnstampedDevelopmentBuild() {
    let info = AppVersionInfo(infoDictionary: [:])

    #expect(info.versionText == "v未知（构建 未知）")
    #expect(info.revisionText == "开发构建")
    #expect(info.buildDate == nil)
}
