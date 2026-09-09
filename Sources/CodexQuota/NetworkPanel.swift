import AppKit
import SwiftUI

/// Show observations and next steps, not an inferred claim about the user's proxy software.
struct NetworkPanel: View {
    let model: AppModel
    var onRelogin: () -> Void = {}

    var body: some View {
        let report = model.connectionReport ?? ConnectionDiagnostics.skeletonReport()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("网络诊断", systemImage: "network").font(.headline)
                Spacer()
                Text("检测于 \(report.startedAt.formatted(date: .numeric, time: .shortened))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: verdictIcon(report.verdict))
                            .foregroundStyle(verdictColor(report.verdict))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(report.conclusion).font(.caption.weight(.medium))
                            if !report.nextStep.isEmpty {
                                Text(report.nextStep).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    proxySection(report)
                    VStack(alignment: .leading, spacing: 4) {
                        sectionTitle("TUN / 路由线索")
                        Text(report.route.summary).font(.caption2)
                        Text(report.route.explanation)
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("仅查询本机到 \(RouteEvidence.referenceAddress) 的路由，不发包；不能据此确定 OpenAI 的实际出口。")
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    Divider()
                    sectionTitle("站点 HTTP 探测")
                    VStack(spacing: 6) {
                        ForEach(report.endpoints) { endpoint in
                            HStack(spacing: 5) {
                                Text(endpoint.name).font(.caption2)
                                if endpoint.direct {
                                    Text("跳过系统代理")
                                        .font(.system(size: 8))
                                        .foregroundStyle(.secondary)
                                        .help("只跳过系统代理设置，仍可能经过 TUN/VPN；不是物理直连测试")
                                }
                                Spacer(minLength: 4)
                                endpointStatus(endpoint.status)
                            }
                        }
                    }
                    Text("收到 HTTP 401/403 也表示有响应，不代表业务权限正常；本检测不验证额度接口或 Codex 进程的实际出口。")
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Text("本机 Codex 登录").font(.caption2)
                        Spacer()
                        Text(report.codexLoginStatus)
                            .font(.caption2)
                            .foregroundStyle(report.codexLoginStatus == "未登录" ? Color.orange : Color.secondary)
                            .lineLimit(2)
                    }
                    reauthStatusView
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .scrollIndicators(.hidden)
            Divider()
            HStack {
                if model.isRunningConnectionTest {
                    ProgressView().controlSize(.mini)
                    Text("检测中…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新检测") { model.testConnection(andRefreshQuotaOnHealthy: true) }
                    .disabled(model.isRunningConnectionTest)
                if report.verdict == .needsLogin {
                    Button("重新登录", action: onRelogin)
                }
            }
            Text("站点探测不携带登录信息，登录状态只读。手动重测通过后会尝试刷新额度。")
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 360, height: min(540, max(320, (NSScreen.main?.visibleFrame.height ?? 850) - 48)))
        .focusEffectDisabled()
        .onAppear {
            if !model.isRunningConnectionTest { model.testConnection() }
        }
    }

    private func proxySection(_ report: ConnectionReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("全局系统代理设置")
            Text(report.proxy.summary).font(.caption2)
            ForEach(report.proxy.entries) { entry in
                HStack(spacing: 6) {
                    Text(entry.label).frame(width: 40, alignment: .leading)
                    Text(entry.value).font(.caption2.monospaced())
                    Spacer(minLength: 0)
                    if !entry.isLocal {
                        Text("远端，未探测").foregroundStyle(.secondary)
                    } else if let connected = entry.portListening {
                        Text(connected ? "TCP 可连接" : "TCP 未连通")
                            .foregroundStyle(connected ? Color.secondary : Color.orange)
                    } else if report.isComplete {
                        Text("未确认").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .font(.caption2)
            }
            if !report.proxy.invalidProtocols.isEmpty {
                Text(report.proxy.invalidProtocols.joined(separator: "、") + " 配置缺少地址或有效端口")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if report.proxy.pacEnabled || report.proxy.discoveryEnabled {
                Text("自动代理由系统决定；这里不读取脚本内容或展开其中的代理地址。")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var reauthStatusView: some View {
        switch model.reauthStatus {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("请在浏览器中完成 Codex 授权，完成后自动刷新。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text("登录未能启动：\(message)")
                .font(.caption2).foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func endpointStatus(_ status: EndpointProbe.Status) -> some View {
        switch status {
        case .testing:
            ProgressView().controlSize(.mini)
        case .reachable(let detail):
            Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.green)
        case .unreachable(let detail):
            Text(detail).font(.caption2).foregroundStyle(.orange)
        }
    }

    private func verdictIcon(_ verdict: ConnectionReport.Verdict) -> String {
        switch verdict {
        case .testing: return "dot.radiowaves.left.and.right"
        case .ok: return "checkmark.circle.fill"
        case .needsLogin: return "person.crop.circle.badge.exclamationmark"
        case .networkIssue: return "exclamationmark.triangle.fill"
        case .unconfirmed: return "questionmark.circle"
        }
    }

    private func verdictColor(_ verdict: ConnectionReport.Verdict) -> Color {
        switch verdict {
        case .testing, .unconfirmed: return .secondary
        case .ok: return .green
        case .needsLogin, .networkIssue: return .orange
        }
    }
}
