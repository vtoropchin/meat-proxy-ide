import AppKit
import Core
import SwiftUI

/// Лист «Squash Commits» над окном проекта: сообщение нового коммита, предупреждение об уже
/// отправленных коммитах, кнопки Squash и Cancel. Ошибка git — алертом поверх листа.
@MainActor
public enum SquashSheet {
    public static func present(_ model: SquashDialogModel, over parent: NSWindow, onDone: @escaping @MainActor () -> Void = {}) {
        guard parent.attachedSheet == nil else { return }
        let sheet = makeWindow(model) { [weak parent] sheet, squashed in
            parent?.endSheet(sheet)
            if squashed { onDone() }
        }
        parent.beginSheet(sheet)
        Task { await model.load() }
    }

    /// Окно листа (отдельно — для тестов без показа). `close(sheet, squashed)`.
    static func makeWindow(_ model: SquashDialogModel, close: @escaping @MainActor (NSWindow, Bool) -> Void) -> NSWindow {
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.backgroundColor = .theme(.windowBackground)
        sheet.contentView = NSHostingView(rootView: SquashView(
            model: model,
            close: { [weak sheet] squashed in sheet.map { close($0, squashed) } },
            showFailure: { [weak sheet] failure in
                guard let sheet else { return }
                let alert = NSAlert()
                alert.messageText = failure.title
                alert.informativeText = [failure.explanation, failure.details].filter { !$0.isEmpty }.joined(separator: "\n\n")
                alert.alertStyle = .warning
                alert.beginSheetModal(for: sheet)
            }))
        return sheet
    }
}

struct SquashView: View {
    @Bindable var model: SquashDialogModel
    let close: @MainActor (Bool) -> Void
    let showFailure: @MainActor (GitFailureMessage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Squash Commits", tableName: "UIGit", comment: "Sheet title")
                .font(.headline)
                .foregroundStyle(Color.theme(.textPrimary))
            Text(String(localized: "\(model.plan.squashed.count) commits will be combined into one", table: "UIGit", comment: "Squash sheet hint: number of commits"))
                .font(.caption)
                .foregroundStyle(Color.theme(.textSecondary))
            TextEditor(text: $model.message)
                .noFocusRing()
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.theme(.separator)))
                .disabled(model.isRunning)
            if model.isPublished {
                Text("Some of these commits are already pushed. Squashing rewrites history, so you will need to force push.", tableName: "UIGit", comment: "Squash sheet warning")
                    .font(.caption)
                    .foregroundStyle(Color.theme(.statusWarning))
            }
            if model.publishCheckFailed {
                Text("Could not check whether these commits are already pushed. If they are, you will need to force push.", tableName: "UIGit", comment: "Squash sheet warning: remote check failed")
                    .font(.caption)
                    .foregroundStyle(Color.theme(.statusWarning))
            }
            HStack {
                if model.isRunning || !model.isLoaded { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "Cancel", table: "UIGit", comment: "Button")) { close(false) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isRunning)
                Button(String(localized: "Squash", table: "UIGit", comment: "Button")) {
                    Task {
                        if await model.squash() {
                            close(true)
                        } else if let failure = model.failure {
                            showFailure(failure)
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSquash)
            }
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 320, alignment: .topLeading)
        .background(Color.theme(.panelBackground))
    }
}

extension SquashUnavailability {
    /// Почему пункт недоступен — подсказка меню.
    var explanation: String {
        switch self {
        case .notEnoughCommits: String(localized: "Select at least two commits", table: "UIGit", comment: "Squash unavailable reason")
        case .detachedHead: String(localized: "HEAD is detached: check out a branch first", table: "UIGit", comment: "Squash unavailable reason")
        case .operationInProgress: String(localized: "Finish the merge, rebase, cherry-pick or revert in progress first", table: "UIGit", comment: "Squash unavailable reason")
        case .headNotInHistory: String(localized: "The current branch tip is not in the log", table: "UIGit", comment: "Squash unavailable reason")
        case .notOnFirstParentChain: String(localized: "Selected commits are not on the current branch", table: "UIGit", comment: "Squash unavailable reason")
        case .notContiguous: String(localized: "Selected commits must be consecutive", table: "UIGit", comment: "Squash unavailable reason")
        case .containsMerge: String(localized: "Merge commits cannot be squashed", table: "UIGit", comment: "Squash unavailable reason")
        }
    }
}
