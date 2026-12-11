import AppKit
import Core
import SwiftUI

/// Окно «Hosting Accounts»: под каким аккаунтом репозиторий подключён к каждому хостингу.
@MainActor
public final class HostingAccountsWindowController: NSWindowController {
    public let model: HostingAccountsModel

    public init(model: HostingAccountsModel) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Hosting Accounts — \(model.title)"
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = NSHostingView(rootView: HostingAccountsView(model: model))
        window.center()
        super.init(window: window)
        Task { await model.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

struct HostingAccountsView: View {
    let model: HostingAccountsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Remotes").font(.headline).foregroundStyle(Color.theme(.textPrimary))
                Spacer()
                if model.isLoading { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await model.reload() } }.disabled(model.isLoading)
            }
            .padding(12)
            Divider().overlay(Color.theme(.separator))
            if let error = model.errorMessage {
                Text(error).foregroundStyle(Color.theme(.statusError)).padding(12)
            }
            if model.rows.isEmpty && !model.isLoading && model.errorMessage == nil {
                Text("No remotes").foregroundStyle(Color.theme(.textSecondary)).padding(12)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.rows) { row in
                        HostingAccountRowView(row: row, model: model)
                        Divider().overlay(Color.theme(.separator))
                    }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 220)
        .background(Color.theme(.panelBackground))
    }
}

struct HostingAccountRowView: View {
    let row: HostingAccountRow
    let model: HostingAccountsModel
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.remoteName).bold().foregroundStyle(Color.theme(.textPrimary))
                Text(row.hosting).foregroundStyle(Color.theme(.textSecondary))
                Spacer()
                Text(row.status).foregroundStyle(color(for: row.tone)).multilineTextAlignment(.trailing)
            }
            Text(row.url).font(.caption).foregroundStyle(Color.theme(.textSecondary)).textSelection(.enabled)
            actionView
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var actionView: some View {
        switch row.action {
        case .none:
            EmptyView()
        case .enterToken(let target):
            HStack {
                SecureField("Personal access token for \(target.host)", text: $token)
                    .noFocusRing()
                Button("Save to Keychain") {
                    let value = token
                    token = ""
                    Task { await model.saveToken(value, for: target) }
                }
                .disabled(token.isEmpty || model.isLoading)
            }
        case .chooseKind(let host):
            HStack {
                Button("GitHub") { Task { await model.setKind(.github, forHost: host) } }
                Button("GitLab") { Task { await model.setKind(.gitlab, forHost: host) } }
            }
            .disabled(model.isLoading)
        case .trustCertificate(let host, let fingerprint):
            VStack(alignment: .leading, spacing: 4) {
                Text("SHA-256: \(HostingAccountsPresenter.formatFingerprint(fingerprint))")
                    .font(.caption.monospaced()).foregroundStyle(Color.theme(.textSecondary)).textSelection(.enabled)
                Button("Trust this certificate of \(host)") {
                    Task { await model.pinCertificate(fingerprint, forHost: host) }
                }
                .disabled(model.isLoading)
            }
        }
    }

    private func color(for tone: HostingAccountRow.Tone) -> Color {
        switch tone {
        case .connected: .theme(.statusSuccess)
        case .warning: .theme(.statusWarning)
        case .error: .theme(.statusError)
        case .neutral: .theme(.textSecondary)
        }
    }
}
