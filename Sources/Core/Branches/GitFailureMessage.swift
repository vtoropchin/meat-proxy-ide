import Foundation

/// Понятное сообщение о неудачной git-операции для диалога: что не получилось, почему и что
/// делать, плюс исходный текст git под «подробностями».
public struct GitFailureMessage: Equatable, Sendable, Identifiable {
    /// «Push failed».
    public var title: String
    /// Причина и что делать.
    public var explanation: String
    /// Сообщение git (stderr); пустое — нет.
    public var details: String
    public var kind: GitError.Kind

    public var id: String { title + "\n" + explanation + "\n" + details }

    public init(title: String, explanation: String, details: String, kind: GitError.Kind) {
        self.title = title
        self.explanation = explanation
        self.details = details
        self.kind = kind
    }

    /// `operation` — название действия для заголовка («Push», «Checkout»).
    public init(operation: String, error: any Error) {
        let gitError = error as? GitError ?? GitError(kind: .commandFailed, message: String(describing: error))
        if gitError.kind == .commandFailed, gitError.arguments.isEmpty, !gitError.message.isEmpty {
            // Ошибка модели, а не git: её текст и есть объяснение.
            self.init(title: Self.title(for: operation), explanation: gitError.message, details: "", kind: .commandFailed)
            return
        }
        self.init(
            title: Self.title(for: operation), explanation: Self.explanation(for: gitError.kind),
            details: gitError.message, kind: gitError.kind)
    }

    private static func title(for operation: String) -> String {
        String(localized: "\(operation) failed", table: "Core", comment: "Alert title; %@ is the name of the failed operation (Push, Checkout, Rename…)")
    }

    static func explanation(for kind: GitError.Kind) -> String {
        switch kind {
        case .executableNotFound:
            String(localized: "Git was not found. Install the Xcode Command Line Tools or Git and reopen the project.", table: "Core", comment: "Explanation of a failed git operation")
        case .notARepository:
            String(localized: "The folder is no longer a Git repository.", table: "Core", comment: "Explanation of a failed git operation")
        case .authenticationFailed:
            String(localized: "The remote rejected your credentials or none were found. For an HTTPS remote on GitHub or GitLab, sign in with gh auth login (glab auth login) or add a personal access token in the Remotes window; for SSH, check the SSH agent.", table: "Core", comment: "Explanation of a failed git operation")
        case .networkUnavailable:
            String(localized: "The remote is unreachable. Check the network connection and the remote address.", table: "Core", comment: "Explanation of a failed git operation")
        case .pushRejected:
            String(localized: "The remote has commits that you do not have. Update the project (⌘T), then push again.", table: "Core", comment: "Explanation of a failed git operation")
        case .remoteRejected:
            String(localized: "The server declined the push (protected branch or server hook). Updating the project will not help.", table: "Core", comment: "Explanation of a failed git operation")
        case .conflicts:
            String(localized: "The operation stopped on conflicts. Resolve them in the changed files, then continue or abort the operation.", table: "Core", comment: "Explanation of a failed git operation")
        case .nothingToCommit:
            String(localized: "There is nothing to commit.", table: "Core", comment: "Explanation of a failed git operation")
        case .localChangesWouldBeOverwritten:
            String(localized: "Your local changes would be overwritten. Commit or roll back them and try again.", table: "Core", comment: "Explanation of a failed git operation")
        case .branchNotFullyMerged:
            String(localized: "The branch has commits that are not merged into its upstream or the current branch.", table: "Core", comment: "Explanation of a failed git operation")
        case .indexLocked:
            String(localized: "Another Git process is working with this repository (index.lock). Wait for it to finish and try again.", table: "Core", comment: "Explanation of a failed git operation")
        case .patchDoesNotApply:
            String(localized: "The changes no longer apply to the index. Refresh and try again.", table: "Core", comment: "Explanation of a failed git operation")
        case .unexpectedOutput:
            String(localized: "Git returned output that could not be read.", table: "Core", comment: "Explanation of a failed git operation")
        case .commandFailed:
            String(localized: "Git reported an error.", table: "Core", comment: "Explanation of a failed git operation")
        }
    }
}
