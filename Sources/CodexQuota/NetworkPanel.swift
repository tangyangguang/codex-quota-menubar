import SwiftUI

/// 网络诊断面板：从底部工具栏的网络按钮打开，任何时候都可检测代理/OpenAI 健康度。
/// 国内用户普遍依赖代理访问 OpenAI，因此这是一个常驻工具而非错误页的附属功能。
struct NetworkPanel: View {
    let model: AppModel
    var onRetry: () -> Void = {}
    var onRelogin: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("网络诊断", systemImage: "network")
                    .font(.headline)
                Spacer()
                Button {
                    model.testConnection()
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

            if let report = model.connectionReport {
                reportView(report)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.isRunningConnectionTest ? "正在检测网络与代理…" : "点击右上角按钮开始检测")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(height: 120)
            }

            reauthStatusView

            HStack {
                Spacer()
                Button("重试刷新") {
                    onRetry()
                }
                if model.connectionReport?.verdict == .needsLogin {
                    Button("重新登录") {
                        onRelogin()
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 350)
        .onAppear {
            // 每次打开都重新检测，确保显示的是当前网络状态。
            if !model.isRunningConnectionTest {
                model.testConnection()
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
    private func reportView(_ report: ConnectionReport) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(report.proxyDescription)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Divider().padding(.vertical, 1)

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
                Text("Codex 登录")
                    .font(.caption2)
                    .foregroundStyle(.primary)
                Spacer()
                Text(report.codexLoginStatus)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(report.codexLoginStatus == "未登录" ? .orange : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Divider().padding(.vertical, 1)

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: verdictIcon(report.verdict))
                    .font(.caption2)
                    .foregroundStyle(verdictColor(report.verdict))
                Text(report.conclusion)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

    private func verdictIcon(_ verdict: ConnectionReport.Verdict) -> String {
        switch verdict {
        case .ok: return "checkmark.circle.fill"
        case .needsLogin: return "person.crop.circle.badge.exclamationmark"
        case .offline, .proxyBlocked: return "exclamationmark.triangle.fill"
        }
    }

    private func verdictColor(_ verdict: ConnectionReport.Verdict) -> Color {
        verdict == .ok ? .green : .orange
    }
}
