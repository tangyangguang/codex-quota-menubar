import Foundation

struct AppVersionInfo: Equatable, Sendable {
    let version: String
    let build: String
    let gitRevision: String?
    let buildDate: String?

    init(infoDictionary: [String: Any]) {
        version = infoDictionary["CFBundleShortVersionString"] as? String ?? "未知"
        build = infoDictionary["CFBundleVersion"] as? String ?? "未知"
        gitRevision = Self.nonEmpty(infoDictionary["CodexGitRevision"] as? String)
        buildDate = Self.nonEmpty(infoDictionary["CodexBuildDate"] as? String)
    }

    static var current: AppVersionInfo {
        AppVersionInfo(infoDictionary: Bundle.main.infoDictionary ?? [:])
    }

    var versionText: String { "v\(version)（构建 \(build)）" }

    var revisionText: String {
        guard let gitRevision else { return "开发构建" }
        return String(gitRevision.prefix(12))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}
