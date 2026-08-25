import AppKit
import SwiftUI

struct PopoverView: View {
    @Bindable var model: AppModel
    @State private var isShowingSettings = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 E HH:mm"
        return formatter
    }()

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let nextRefreshFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        Group {
            if isShowingSettings {
                settingsView
            } else {
                mainView
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    // MARK: - 主页面

    private var mainView: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerBar
            identityCard
            bigQuota
            quotaDetailsSection
            resetPlanSection
            statusSection
            Divider()
            footer
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("Codex 额度")
                    .font(.headline)
            }
            Spacer()
            if model.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                model.settingsDidAppear()
                withAnimation(.easeInOut(duration: 0.15)) {
                    isShowingSettings = true
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .focusable(false)
            .foregroundStyle(.secondary)
            .help("设置")
        }
    }

    @ViewBuilder
    private var identityCard: some View {
        if let installation = model.displaySnapshot?.installation {
            HStack(spacing: 8) {
                Circle()
                    .fill(Self.planAccentColor(planType: installation.planType, accountType: installation.accountType))
                    .frame(width: 8, height: 8)
                Text(Self.identityTitle(for: installation))
                    .font(.callout.weight(.medium))
                Spacer()
                if installation.requiresOpenaiAuth {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .help("账号需要重新走 OpenAI 认证")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    @ViewBuilder
    private var bigQuota: some View {
        if let window = model.displayWindow {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(QuotaSnapshot.format(percent: window.remainingPercent))
                        .font(.system(size: 56, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("%")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                Text(WindowKindDisplay.subtitle(for: window, preference: model.windowPreference))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.windowPreferenceIsFallback {
                Label("当前账号未返回 \(model.windowPreference.label)，已自动回退", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        } else if model.isRefreshing {
            Text("正在读取额度…")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(height: 70, alignment: .leading)
        } else {
            Text("暂无额度数据")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(height: 70, alignment: .leading)
        }

        if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 额度详情

    @ViewBuilder
    private var quotaDetailsSection: some View {
        if let installation = model.displaySnapshot?.installation {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("额度详情")
                detailRow(label: "套餐", value: Self.planDisplayName(planType: installation.planType))
                if let email = installation.accountEmail, !email.isEmpty {
                    detailRow(label: "账号", value: email)
                }
                detailRow(
                    label: "登录方式",
                    value: AccountProvider(raw: installation.accountType).displayName
                )
                if model.displaySnapshot?.additionalBucketCount ?? 0 > 0 {
                    detailRow(
                        label: "配额桶",
                        value: "\(model.displaySnapshot?.additionalBucketCount ?? 0) 个额外"
                    )
                }
            }
        }
    }

    // MARK: - 重置计划

    @ViewBuilder
    private var resetPlanSection: some View {
        if let window = model.displayWindow {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("重置计划")
                detailRow(
                    label: "\(WindowKindDisplay.shortLabel(for: window.kind))后重置",
                    value: Self.dateFormatter.string(from: window.resetsAt)
                )
                detailRow(
                    label: "窗口长度",
                    value: Self.windowLengthText(minutes: window.windowMinutes)
                )
                if let secondary = model.secondaryWindow {
                    detailRow(
                        label: "\(WindowKindDisplay.shortLabel(for: secondary.kind))窗口",
                        value: "\(QuotaSnapshot.format(percent: secondary.remainingPercent))% 剩余 · \(Self.shortDateFormatter.string(from: secondary.resetsAt))"
                    )
                }
            }
        }
    }

    // MARK: - 状态

    @ViewBuilder
    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("状态")
            if let source = model.displaySnapshot?.source {
                HStack(spacing: 8) {
                    Text("数据源")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Circle()
                        .fill(source == .appServer ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(source.rawValue)
                        .foregroundStyle(.primary)
                }
                .font(.system(size: 12))
            }
            if let observedAt = model.displaySnapshot?.observedAt {
                HStack(spacing: 8) {
                    Text("最后更新")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.timeFormatter.string(from: observedAt))
                        .monospacedDigit()
                    if model.isShowingStaleData {
                        Text("（刷新未成功）")
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 12))
            }
            // 下次刷新：基于 observedAt + refreshInterval 推算
            if let observedAt = model.displaySnapshot?.observedAt {
                let next = observedAt.addingTimeInterval(model.refreshInterval.seconds)
                HStack(spacing: 8) {
                    Text("下次刷新")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.nextRefreshFormatter.string(from: next))
                        .monospacedDigit()
                    Text("（\(model.refreshInterval.label)后）")
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 12))
            }
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - 设置页面

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isShowingSettings = false
                    }
                } label: {
                    Image(systemName: "chevron.left")
                    Text("返回")
                }
                .buttonStyle(.plain)
                .focusable(false)
                .font(.callout)
                .foregroundStyle(.secondary)

                Spacer()

                Text("设置")
                    .font(.headline)
            }

            Divider()

            // 显示窗口
            VStack(alignment: .leading, spacing: 4) {
                Text("显示窗口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(WindowPreference.allCases) { pref in
                    preferenceRow(pref: pref)
                }
                Text("菜单栏和面板会显示所选窗口的剩余百分比。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }

            Divider()

            // 账号选择
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("显示哪个 Codex 账号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.isInspectingInstallations {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                Picker("", selection: $model.selectedInstallationID) {
                    Text("自动选择（优先 ChatGPT）")
                        .tag("")
                    ForEach(model.installations) { installation in
                        Text("\(installation.displayName) · \(installation.accountLabel)")
                            .tag(installation.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("选定后只读取该安装，不会静默切换到其他账号。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Divider()

            // 刷新间隔
            VStack(alignment: .leading, spacing: 4) {
                Text("自动刷新间隔")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(RefreshInterval.allCases) { interval in
                    Button {
                        model.refreshInterval = interval
                    } label: {
                        HStack {
                            Text(interval.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if model.refreshInterval == interval {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 5)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(model.refreshInterval == interval
                                      ? Color.primary.opacity(0.06)
                                      : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .font(.callout)
                }
            }
        }
    }

    // MARK: - 辅助

    private func preferenceRow(pref: WindowPreference) -> some View {
        Button {
            model.windowPreference = pref
        } label: {
            HStack {
                Text(pref.label)
                    .foregroundStyle(.primary)
                Spacer()
                if model.windowPreference == pref {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(model.windowPreference == pref
                          ? Color.primary.opacity(0.06)
                          : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .focusable(false)
        .font(.callout)
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .tracking(0.5)
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 12))
    }

    private static func planDisplayName(planType: String?) -> String {
        switch planType {
        case "free": return "Free"
        case "go": return "Go"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business", "self_serve_business_usage_based": return "Business"
        case "enterprise", "enterprise_cbp_usage_based": return "Enterprise"
        case "edu": return "Edu"
        case nil, "": return "未识别"
        default: return planType!
        }
    }

    /// 身份卡上的标题：`套餐 · 登录方式`。
    private static func identityTitle(for installation: CodexInstallation) -> String {
        let plan = planDisplayName(planType: installation.planType)
        let provider = AccountProvider(raw: installation.accountType).displayName
        if plan == "未识别" {
            return provider
        }
        return "\(plan) · \(provider)"
    }

    /// plan 颜色映射。用于身份卡圆点。
    static func planAccentColor(planType: String?, accountType: String?) -> Color {
        if accountType == "amazonBedrock" { return .orange }
        switch planType {
        case "free": return .gray
        case "go": return .teal
        case "plus": return .blue
        case "pro": return .purple
        case "prolite": return .indigo
        case "team": return .orange
        case "business", "self_serve_business_usage_based": return .orange
        case "enterprise", "enterprise_cbp_usage_based": return .red
        case "edu": return .green
        default: return .gray
        }
    }

    private static func windowLengthText(minutes: Double) -> String {
        if minutes <= 0 { return "未知" }
        let days = minutes / (24 * 60)
        if abs(days - days.rounded()) < 0.05 {
            return "\(Int(days.rounded())) 天"
        }
        let hours = minutes / 60
        if abs(hours - hours.rounded()) < 0.05 {
            return "\(Int(hours.rounded())) 小时"
        }
        return String(format: "%.0f 分钟", minutes)
    }
}

/// 集中处理窗口 kind 在 UI 文案中的渲染。
enum WindowKindDisplay {
    static func shortLabel(for kind: RateWindowKind) -> String {
        switch kind {
        case .short: return "短窗口"
        case .weekly: return "周"
        case .monthly: return "月"
        case .other: return "用量"
        }
    }

    /// 大数字下方的副标题。
    /// - 服务端提供了 `label`（如 "Codex 5h"）就优先用。
    /// - 否则按 kind 渲染中文。
    /// - 用户偏好是 weekly / monthly 但被回退时，副标题会注明实际生效的窗口。
    static func subtitle(for window: RateWindow, preference: WindowPreference) -> String {
        let base: String
        if let label = window.label, !label.isEmpty {
            base = "\(label) 剩余"
        } else {
            switch window.kind {
            case .short: return "短窗口剩余"
            case .weekly: return "周度剩余"
            case .monthly: return "月度剩余"
            case .other: return "用量剩余"
            }
        }
        return "\(base)"
    }
}
