import SwiftUI

/// 网络诊断面板：从底部工具栏的网络按钮打开，任何时候都可检测代理/OpenAI 健康度。
/// 国内用户普遍依赖代理访问 OpenAI，因此这是一个常驻工具而非错误页的附属功能。
/// 检测中也渲染完整骨架（要测的网站列表、代理信息立即显示），结果逐项填充。
struct NetworkPanel: View {
    let model: AppModel
    var onRelogin: () -> Void = {}

    var body: some View {
        // AppModel 开始检测时会立即给骨架报告；nil 时本地兜底一个骨架，结构始终完整。
        let report = model.connectionReport ?? ConnectionDiagnostics.skeletonReport()
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("网络诊断", systemImage: "network")
                    .font(.headline)
                Spacer()
                Button {
                    model.testConnection(andRefreshQuotaOnHealthy: true)
                } label: {
                    if model.isRunningConnectionTest {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(.secondary)
                .disabled(model.isRunningConnectionTest)
                .help("重新检测")
            }

            // 系统代理：每条协议一行，等宽对齐；无代理时给出说明。
            sectionTitle("系统代理")
            if report.proxyEntries.isEmpty {
                Text("未检测到系统代理（若用 TUN/增强模式仍可联网）")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            } else {
                VStack(spacing: 3) {
                    ForEach(report.proxyEntries) { entry in
                        HStack(spacing: 8) {
                            Text(entry.label)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .leading)
                            Text(entry.value)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            Spacer()
                            proxyPortStatus(entry, report: report)
                        }
                    }
                }
            }

            sectionTitle("连通性")
            // 端点列表：检测中也完整显示，右侧逐项转圈/出结果。
            VStack(spacing: 5) {
                ForEach(report.endpoints) { endpoint in
                    HStack(spacing: 6) {
                        Text(endpoint.name)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                        if endpoint.direct {
                            Text("直连")
                                .font(.system(size: 8))
                                .padding(.horizontal, 3)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        endpointStatus(endpoint.status)
                    }
                }
                HStack(spacing: 6) {
                    Text("Codex 登录状态")
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .help("只读本机 codex login status 的结果，不发起网络请求、不使用登录凭证")
                    Spacer()
                    if model.isRunningConnectionTest && report.codexLoginStatus == "检测中…" {
                        ProgressView().controlSize(.mini)
                    }
                    Text(report.codexLoginStatus)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(loginColor(report.codexLoginStatus))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            sectionTitle("结论")
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: verdictIcon(report.verdict))
                    .font(.caption2)
                    .foregroundStyle(verdictColor(report.verdict))
                Text(report.conclusion)
                    .font(.caption2)
                    .foregroundStyle(report.isComplete ? .secondary : .tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            reauthStatusView

            HStack {
                Spacer()
                Button {
                    model.testConnection(andRefreshQuotaOnHealthy: true)
                } label: {
                    if model.isRunningConnectionTest {
                        Label("检测中…", systemImage: "hourglass")
                    } else {
                        Label("重新检测", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(model.isRunningConnectionTest)
                if report.verdict == .needsLogin {
                    Button("重新登录") {
                        onRelogin()
                    }
                }
            }

            Text("检测仅匿名访问公开网站首页并读取本机登录状态，不使用你的登录信息。")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(width: 350)
        .onAppear {
            // 每次打开自动检测一次（立即给骨架，不会空白）；自动检测不触发额度刷新。
            if !model.isRunningConnectionTest {
                model.testConnection()
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .tracking(0.5)
            .padding(.top, 2)
    }

    @ViewBuilder
    private func proxyPortStatus(_ entry: ProxyEntry, report: ConnectionReport) -> some View {
        switch entry.portListening {
        case .some(true):
            HStack(spacing: 3) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text("端口正常")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        case .some(false):
            HStack(spacing: 3) {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
                Text("未监听")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
            }
        case nil:
            if report.isComplete {
                Text("—").font(.system(size: 9)).foregroundStyle(.tertiary)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
    }

    @ViewBuilder
    private var reauthStatusView: some View {
        switch model.reauthStatus {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("浏览器已打开，请在浏览器中完成 Codex 授权，授权后会自动刷新。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failed(let message):
            Text("登录未能启动：\(message)")
                .font(.caption2)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func endpointStatus(_ status: EndpointProbe.Status) -> some View {
        switch status {
        case .testing:
            ProgressView().controlSize(.mini)
        case .reachable(let detail):
            HStack(spacing: 4) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.green)
            }
        case .unreachable(let detail):
            HStack(spacing: 4) {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.orange)
            }
        }
    }

    private func loginColor(_ status: String) -> Color {
        if status == "未登录" { return .orange }
        if status.hasPrefix("已登录") { return .green }
        if status == "检测中…" { return Color.secondary.opacity(0.5) }
        return .secondary
    }

    private func verdictIcon(_ verdict: ConnectionReport.Verdict) -> String {
        switch verdict {
        case .testing: return "dot.radiowaves.left.and.right"
        case .ok: return "checkmark.circle.fill"
        case .needsLogin: return "person.crop.circle.badge.exclamationmark"
        case .offline, .proxyBlocked: return "exclamationmark.triangle.fill"
        }
    }

    private func verdictColor(_ verdict: ConnectionReport.Verdict) -> Color {
        switch verdict {
        case .testing: return .secondary
        case .ok: return .green
        case .needsLogin, .offline, .proxyBlocked: return .orange
        }
    }
}
