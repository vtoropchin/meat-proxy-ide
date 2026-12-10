import Core

/// Классификация неуспешной команды git по коду выхода и тексту (сообщения — в локали C).
enum GitErrorClassifier {
    static func classify(arguments: [String], exitCode: Int32, stdout: String, stderr: String) -> GitError {
        let message = (stderr.isEmpty ? stdout : stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (stderr + "\n" + stdout).lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { text.contains($0) } }

        let kind: GitError.Kind
        if has("not a git repository") {
            kind = .notARepository
        } else if has(
            "authentication failed", "could not read username", "could not read password",
            "permission denied (publickey", "terminal prompts disabled", "invalid username or password",
            "access denied", "http basic: access denied", "returned error: 403", "returned error: 401",
            // GitHub/GitLab отвечают так на приватный репозиторий без доступа.
            "repository not found")
        {
            kind = .authenticationFailed
        } else if has(
            "could not resolve host", "could not connect to server", "connection refused",
            "connection timed out", "network is unreachable", "failed to connect to",
            "could not read from remote repository", "does not appear to be a git repository")
        {
            kind = .networkUnavailable
        } else if has("[remote rejected]") {
            kind = .remoteRejected
        } else if has("[rejected]", "non-fast-forward", "fetch first") {
            kind = .pushRejected
        } else if has("conflict (", "automatic merge failed", "could not apply", "fix conflicts and then",
            "you have unmerged paths", "needs merge")
        {
            kind = .conflicts
        } else if has("nothing to commit", "no changes added to commit", "nothing added to commit") {
            kind = .nothingToCommit
        } else if has(
            "would be overwritten by", "your local changes to the following files",
            "please commit your changes or stash them", "cannot pull with rebase: you have unstaged changes",
            "cannot rebase: you have unstaged changes")
        {
            kind = .localChangesWouldBeOverwritten
        } else if has("is not fully merged") {
            kind = .branchNotFullyMerged
        } else if has("index.lock") {
            kind = .indexLocked
        } else if has("patch does not apply", "corrupt patch", "patch failed") {
            kind = .patchDoesNotApply
        } else {
            kind = .commandFailed
        }
        return GitError(kind: kind, arguments: arguments, exitCode: exitCode, message: message)
    }
}
