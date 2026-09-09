import Foundation

/// Global OS proxy settings, not per-interface/per-domain settings or proof of a request's path.
struct SystemProxyConfiguration: Equatable, Sendable {
    var entries: [ProxyEntry] = []
    var pacEnabled = false
    var discoveryEnabled = false
    var invalidProtocols: [String] = []
    var isReadable = true

    static func parse(_ settings: [String: Any]?) -> Self {
        guard let settings else { return Self(isReadable: false) }
        var result = Self()
        for name in ["HTTP", "HTTPS", "SOCKS"] {
            guard (settings["\(name)Enable"] as? NSNumber)?.boolValue == true else { continue }
            guard let host = settings["\(name)Proxy"] as? String, !host.isEmpty,
                  let port = settings["\(name)Port"] as? Int, (1...65535).contains(port) else {
                result.invalidProtocols.append(name)
                continue
            }
            result.entries.append(ProxyEntry(label: name, host: host, port: port, portListening: nil))
        }
        result.pacEnabled = (settings["ProxyAutoConfigEnable"] as? NSNumber)?.boolValue == true
        result.discoveryEnabled = (settings["ProxyAutoDiscoveryEnable"] as? NSNumber)?.boolValue == true
        return result
    }

    var summary: String {
        if !isReadable { return "系统代理设置读取失败" }
        var modes = entries.map(\.label) + invalidProtocols
        if pacEnabled { modes.append("PAC") }
        if discoveryEnabled { modes.append("自动发现") }
        return modes.isEmpty ? "未启用全局系统代理" : "已启用：" + modes.joined(separator: "、")
    }
}

/// A single local routing-table lookup. It does not contact the address or prove OpenAI's route.
enum RouteEvidence: Equatable, Sendable {
    static let referenceAddress = "1.1.1.1"
    case checking
    case interface(String)
    case unavailable

    static func parse(_ output: String) -> Self {
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, parts[0] == "interface:" else { continue }
            let name = String(parts[1])
            guard name.range(of: "^[A-Za-z][A-Za-z0-9_.-]{0,31}$", options: .regularExpression) != nil else { continue }
            return .interface(name)
        }
        return .unavailable
    }

    var isTunnel: Bool {
        guard case .interface(let name) = self else { return false }
        return ["utun", "tun", "tap", "ppp", "ipsec"].contains { prefix in
            let suffix = name.dropFirst(prefix.count)
            return name.hasPrefix(prefix) && !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
    }

    var summary: String {
        switch self {
        case .checking: return "正在读取本机路由…"
        case .unavailable: return "未能读取抽样路由"
        case .interface(let name):
            return isTunnel ? "检测到隧道路由：\(name)" : "抽样路由接口：\(name)"
        }
    }

    var explanation: String {
        if isTunnel {
            return "可能来自 TUN/VPN；与系统代理开关是两回事。"
        }
        switch self {
        case .checking: return "读取本机路由，不建立网络连接。"
        case .unavailable: return "路由信息未知，不影响下方站点探测。"
        case .interface: return "其他目标或 IPv6 流量仍可能经过 TUN/VPN。"
        }
    }
}
