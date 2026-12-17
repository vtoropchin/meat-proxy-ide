import AppKit
import Core
import SwiftUI

/// Окно «Remotes»: remote репозитория окна проекта, их хостинг и под каким аккаунтом они подключены.
/// Закрывается вместе с окном проекта.
@MainActor
public final class HostingAccountsWindowController: NSWindowController, NSWindowDelegate {
    public let model: HostingAccountsModel
    private let onClose: () -> Void
    private var projectWindowObserver: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - projectWindow: окно проекта; при его закрытии закрывается и это окно.
    ///   - onClose: окно закрыто (владелец забывает контроллер).
    public init(model: HostingAccountsModel, projectWindow: NSWindow? = nil, onClose: @escaping () -> Void = {}) {
        self.model = model
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = Self.title(for: model)
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = NSHostingView(rootView: HostingAccountsView(model: model))
        window.center()
        super.init(window: window)
        window.delegate = self
        if let projectWindow {
            projectWindowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: projectWindow, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
        Task { await model.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// «Remotes — <проект>».
    public static func title(for model: HostingAccountsModel) -> String {
        String(localized: "Remotes — \(model.title)", table: "UIGit", comment: "Remotes window title; argument is the project name")
    }

    /// Показать окно поверх остальных.
    public func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        if let projectWindowObserver { NotificationCenter.default.removeObserver(projectWindowObserver) }
        projectWindowObserver = nil
        onClose()
    }
}

struct HostingAccountsView: View {
    let model: HostingAccountsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Remotes", tableName: "UIGit", comment: "Remotes window header").font(.headline).foregroundStyle(Color.theme(.textPrimary))
                Spacer()
                if model.isLoading { ProgressView().controlSize(.small) }
                Button(String(localized: "Refresh", table: "UIGit", comment: "Button")) { Task { await model.reload() } }.disabled(model.isLoading)
            }
            .padding(12)
            Divider().overlay(Color.theme(.separator))
            if let error = model.errorMessage {
                Text(error).foregroundStyle(Color.theme(.statusError)).padding(12)
            }
            if model.rows.isEmpty && !model.isLoading && model.errorMessage == nil {
                Text("No remotes", tableName: "UIGit", comment: "Remotes window empty state").foregroundStyle(Color.theme(.textSecondary)).padding(12)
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
    /// Поле PAT открыто кнопкой «Set Token…».
    @State private var isEnteringToken = false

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
        .onChange(of: row.action) {
            // Недописанный токен не переживает смену состояния строки.
            token = ""
            isEnteringToken = false
        }
    }

    @ViewBuilder private var actionView: some View {
        switch row.action {
        case .none:
            EmptyView()
        case .enterToken(let target):
            if isEnteringToken {
                HStack {
                    SecureField(String(localized: "Personal access token for \(target.host)", table: "UIGit", comment: "Token field placeholder; argument is the host"), text: $token)
                        .noFocusRing()
                        .onSubmit(saveToken(for: target))
                    Button(String(localized: "Save to Keychain", table: "UIGit", comment: "Button"), action: saveToken(for: target))
                        .disabled(token.isEmpty || model.isLoading)
                    Button(String(localized: "Cancel", table: "UIGit", comment: "Button")) {
                        token = ""
                        isEnteringToken = false
                    }
                }
            } else {
                Button(String(localized: "Set Token…", table: "UIGit", comment: "Button")) { isEnteringToken = true }
                    .disabled(model.isLoading)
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
                Button(String(localized: "Trust this certificate of \(host)", table: "UIGit", comment: "Button; argument is the host")) {
                    Task { await model.pinCertificate(fingerprint, forHost: host) }
                }
                .disabled(model.isLoading)
            }
        }
    }

    /// Токен уходит в Keychain и стирается из поля; значение нигде не показывается.
    private func saveToken(for target: HostingTarget) -> () -> Void {
        {
            guard !token.isEmpty else { return }
            let value = token
            token = ""
            isEnteringToken = false
            Task { await model.saveToken(value, for: target) }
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
