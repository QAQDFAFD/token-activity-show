import AppKit
import SwiftUI
import TokenBarCore

struct ProviderCardView: View {
    let report: ProviderReport
    let now: Date
    let displayMode: UsageDisplayMode
    var antigravityAccounts: AntigravityAccountsState = .empty
    var onSwitchAntigravityAccount: (String) -> Void = { _ in }
    var onAddAntigravityAccount: () -> Void = {}
    var onCancelAntigravityLogin: () -> Void = {}

    @State private var hovering = false

    private var tint: Color {
        Color(hex: report.info.tintHex)
    }

    var body: some View {
        switch report.state {
        case let .ok(snapshot):
            self.okView(snapshot)
        case let .needsLogin(hint):
            self.messageView(
                title: report.info.name,
                message: "需要登录",
                detail: hint,
                messageColor: .secondary)
        case let .failed(message, hint):
            self.messageView(
                title: report.info.name,
                message: message,
                detail: hint,
                messageColor: .orange)
        }
    }

    private func okView(_ snapshot: ProviderSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ProviderLogo(info: self.report.info)
                Text(self.report.info.name)
                    .font(.system(size: 12.5, weight: .semibold))
                if let plan = snapshot.plan {
                    PlanPill(text: plan)
                }
                Spacer(minLength: 0)
            }

            if self.report.info.id == .antigravity {
                self.accountSection
            }

            if !snapshot.windows.isEmpty {
                VStack(spacing: 7) {
                    ForEach(snapshot.windows) { window in
                        UsageWindowRow(
                            window: window,
                            tint: self.tint,
                            now: self.now,
                            displayMode: self.displayMode)
                    }
                }
                .padding(.leading, 28)
            }

            if let credits = snapshot.creditBalance {
                HStack(spacing: 5) {
                    Image(systemName: "creditcard")
                        .font(.system(size: 9))
                    Text(credits)
                        .font(.system(size: 10))
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 28)
            }

            if let note = snapshot.note, !snapshot.windows.isEmpty {
                Text(note)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(self.hovering ? 0.025 : 0))
        .contentShape(Rectangle())
        .onHover { self.hovering = $0 }
        .contextMenu {
            if let url = self.report.info.dashboardURL {
                Button("打开用量页面") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private func messageView(
        title: String,
        message: String,
        detail: String?,
        messageColor: Color) -> some View
    {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                ProviderLogo(info: self.report.info)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(messageColor)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if self.report.info.id == .antigravity {
                self.accountSection
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contextMenu {
            if let url = self.report.info.dashboardURL {
                Button("打开用量页面") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            AntigravityAccountControl(
                state: self.antigravityAccounts,
                onSwitch: self.onSwitchAntigravityAccount,
                onAdd: self.onAddAntigravityAccount,
                onCancelLogin: self.onCancelAntigravityLogin)
            if let error = self.antigravityAccounts.error, !error.isEmpty {
                Text(error)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 28)
    }
}

private struct PlanPill: View {
    let text: String

    var body: some View {
        Text("· \(text)")
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

private struct AntigravityAccountControl: View {
    let state: AntigravityAccountsState
    let onSwitch: (String) -> Void
    let onAdd: () -> Void
    let onCancelLogin: () -> Void

    private enum Confirmation: Identifiable {
        case switchAccount(AntigravityAccount)
        case addAccount

        var id: String {
            switch self {
            case let .switchAccount(account):
                return "switch-\(account.id)"
            case .addAccount:
                return "add"
            }
        }

        var message: String {
            switch self {
            case let .switchAccount(account):
                return "将把 \(account.email) 的 token 写入本机 agy 登录凭据（钥匙串或 token 文件），额度仍由官方 agy 读取。正在运行的 agy 会话可能继续使用旧账号。"
            case .addAccount:
                return "将调用官方 agy login 打开浏览器登录新账号。已有账号会先保存到 TokenBar；取消登录不会丢失已保存的账号。"
            }
        }
    }

    @State private var confirmation: Confirmation?

    private var alertTitle: String {
        switch self.confirmation {
        case let .switchAccount(account):
            return "切换到 \(account.email)？"
        case .addAccount:
            return "添加 Google 账号？"
        case nil:
            return "Antigravity 账号"
        }
    }

    private var accountTitle: String {
        if self.state.isSwitching { return "切换中…" }
        if let current = self.state.current { return current.email }
        return self.state.accounts.isEmpty ? "登录 Antigravity 账号" : "切换账号"
    }

    var body: some View {
        Group {
            if self.state.isAdding {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("等待浏览器登录…")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button("取消") {
                        self.onCancelLogin()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                }
                .help("已打开 agy 登录页；完成登录后会自动刷新")
            } else {
                Menu {
                    ForEach(self.state.accounts) { account in
                        Button {
                            guard account.id != self.state.currentID else { return }
                            self.confirmation = .switchAccount(account)
                        } label: {
                            if account.id == self.state.currentID {
                                Label(account.email, systemImage: "checkmark")
                            } else {
                                Text(account.email)
                            }
                        }
                        .disabled(self.state.isBusy)
                    }
                    if !self.state.accounts.isEmpty {
                        Divider()
                    }
                    Button {
                        self.confirmation = .addAccount
                    } label: {
                        Label("添加 Google 账号…", systemImage: "person.badge.plus")
                    }
                    .disabled(self.state.isBusy)
                } label: {
                    HStack(spacing: 5) {
                        if self.state.isSwitching {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 11))
                        }
                        Text(self.accountTitle)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 204, alignment: .leading)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(self.state.isBusy)
                .help("切换 Antigravity 账号")
                .accessibilityLabel("Antigravity 当前账号")
                .accessibilityValue(self.state.current?.email ?? "未登录")
            }
        }
        .alert(
            self.alertTitle,
            isPresented: Binding(
                get: { self.confirmation != nil },
                set: { if !$0 { self.confirmation = nil } }),
            presenting: self.confirmation)
        { confirmation in
            switch confirmation {
            case let .switchAccount(account):
                Button("切换") {
                    self.confirmation = nil
                    self.onSwitch(account.id)
                }
                Button("取消", role: .cancel) {
                    self.confirmation = nil
                }
            case .addAccount:
                Button("继续登录") {
                    self.confirmation = nil
                    self.onAdd()
                }
                Button("取消", role: .cancel) {
                    self.confirmation = nil
                }
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }
}

private struct UsageWindowRow: View {
    let window: UsageWindow
    let tint: Color
    let now: Date
    let displayMode: UsageDisplayMode

    private var fillColor: Color {
        SeverityColor.color(for: window.usedPercent, tint: self.tint)
    }

    private var percentColor: Color {
        guard let used = self.window.usedPercent else { return .secondary }
        return used >= 90 ? .red : .primary
    }

    var body: some View {
        let displayedPercent = self.window.percent(for: self.displayMode)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(self.window.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)

                if let reset = Formatting.resetDescription(self.window.resetsAt, now: self.now) {
                    Text("· \(reset)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                }

                Spacer(minLength: 6)

                Text(Formatting.percent(displayedPercent))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(self.percentColor)
                if self.window.usedPercent != nil {
                    Text(self.displayMode.label)
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
            }

            UsageBar(percent: displayedPercent, color: self.fillColor)

            if let detail = self.window.detail {
                Text(detail)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

private struct UsageBar: View {
    let percent: Double?
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                if let percent, percent > 0 {
                    Capsule(style: .continuous)
                        .fill(self.color)
                        .frame(width: max(2, proxy.size.width * CGFloat(min(100, max(0, percent)) / 100)))
                }
            }
        }
        .frame(height: 3.5)
        .accessibilityHidden(true)
    }
}
