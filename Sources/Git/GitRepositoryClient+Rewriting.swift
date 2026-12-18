import Core
import Foundation

/// Squash Commits без затрагивания индекса и рабочего дерева: новые коммиты собираются
/// `commit-tree` из готовых деревьев, ссылка ветки сдвигается `update-ref` с проверкой
/// прежнего значения (решение C5).
extension GitRepositoryClient {
    public func isPublished(_ commit: ObjectID) async throws -> Bool {
        let hex = try Self.fullHex(commit)
        let output = try await executor.run([
            "for-each-ref", "--count=1", "--contains", hex, "--format=%(refname)", "refs/remotes",
        ])
        return !output.stdout.utf8String.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func squash(_ request: SquashRequest) async throws -> SquashResult {
        guard let oldest = request.squashed.first, let newest = request.squashed.last,
            request.branchRef.hasPrefix("refs/heads/")
        else { throw Self.rewriteError("nothing to squash") }
        let message = request.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw Self.rewriteError("empty commit message") }
        let expected = try Self.fullHex(request.expectedHead)

        // Идущий merge/rebase/cherry-pick/revert: история не должна меняться под ним.
        let operation = try await inProgressOperation()
        guard operation == .none else { throw Self.rewriteError("\(operation) is in progress: finish or abort it first") }

        // HEAD должен стоять на ветке плана, а ветка — на вершине плана.
        let symbolic = try await executor.run(["symbolic-ref", "-q", "HEAD"], acceptedExitCodes: [0, 1])
        guard symbolic.exitCode == 0, symbolic.stdout.utf8String.trimmed == request.branchRef else {
            throw Self.rewriteError("HEAD is not on \(request.branchRef)")
        }
        let tip = try await executor.run(["rev-parse", "--verify", request.branchRef]).stdout.utf8String.trimmed
        guard tip == expected else { throw Self.rewriteError("branch moved since the history was read") }

        // Сверка плана с историей: каждый коммит — прямой потомок предыдущего, merge нет.
        var infos: [String: CommitInfo] = [:]
        var previous: String?
        for id in request.squashed + request.descendants {
            let info = try await commitInfo(try Self.fullHex(id))
            if info.parents.count > 1 { throw Self.rewriteError("merge commits cannot be squashed") }
            if let previous, info.parents.first != previous {
                throw Self.rewriteError("selected commits are not contiguous")
            }
            previous = info.id
            infos[info.id] = info
        }
        guard previous == expected else { throw Self.rewriteError("selected commits do not end at HEAD") }

        // Объединённый коммит: дерево самого нового, родитель самого старого, автор самого старого.
        guard let oldestInfo = infos[try Self.fullHex(oldest)], let newestInfo = infos[try Self.fullHex(newest)] else {
            throw Self.rewriteError("unknown commit")
        }
        let squashCommit = try await makeCommit(
            tree: newestInfo.tree, parent: oldestInfo.parents.first, message: Array((message + "\n").utf8),
            author: oldestInfo)
        var head = squashCommit
        for id in request.descendants {
            guard let info = infos[try Self.fullHex(id)] else { throw Self.rewriteError("unknown commit") }
            head = try await makeCommit(tree: info.tree, parent: head, message: info.message, author: info)
        }
        let count = request.squashed.count
        try await executor.run([
            "update-ref", "-m", "squash: \(count) commits", request.branchRef, head, expected,
        ])
        return SquashResult(squashCommit: ObjectID(squashCommit), newHead: ObjectID(head))
    }

    // MARK: Внутреннее

    private struct CommitInfo {
        var id: String
        var tree: String
        var parents: [String]
        var authorName: String
        var authorEmail: String
        var authorDate: String
        var message: [UInt8]
    }

    private func commitInfo(_ hex: String) async throws -> CommitInfo {
        // -z: записи завершаются NUL, сообщение не получает лишнего перевода строки.
        let output = try await executor.run([
            "log", "-1", "-z", "--no-color", "--no-show-signature", "--date=raw",
            "--format=%H%x00%T%x00%P%x00%an%x00%ae%x00%ad%x00%B", hex,
        ]).stdout
        var fields = output.split(separator: 0, maxSplits: 6, omittingEmptySubsequences: false).map(Array.init)
        guard fields.count == 7 else {
            throw GitError(kind: .unexpectedOutput, arguments: ["log", hex], message: output.utf8String)
        }
        var message = fields.removeLast()
        if message.last == 0 { message.removeLast() }
        let text = fields.map(\.utf8String)
        return CommitInfo(
            id: text[0], tree: text[1], parents: text[2].split(separator: " ").map(String.init),
            authorName: text[3], authorEmail: text[4], authorDate: text[5], message: message)
    }

    /// `commit-tree`: автор — переданный, коммиттер — текущий пользователь git. Сообщение — по stdin.
    private func makeCommit(tree: String, parent: String?, message: [UInt8], author: CommitInfo) async throws -> String {
        let output = try await executor.run(
            ["commit-tree", tree] + (parent.map { ["-p", $0] } ?? []), stdin: message,
            environmentOverrides: [
                "GIT_AUTHOR_NAME": author.authorName, "GIT_AUTHOR_EMAIL": author.authorEmail,
                "GIT_AUTHOR_DATE": author.authorDate,
            ])
        return output.stdout.utf8String.trimmed
    }

    private static func fullHex(_ id: ObjectID) throws -> String {
        guard let valid = ObjectID.fullHex(id.hex) else { throw rewriteError("commit needs a full object id") }
        return valid.hex
    }

    private static func rewriteError(_ message: String) -> GitError {
        GitError(kind: .commandFailed, arguments: ["squash"], message: message)
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
