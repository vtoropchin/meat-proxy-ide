import Core
import Foundation

// MARK: ConflictResolving

extension GitRepositoryClient {
    public func resolveConflict(_ path: RepoPath, _ resolution: ConflictFileResolution) async throws {
        let pathspec = ["--", path.rawValue]
        switch resolution {
        case .take(let stage):
            // checkout --ours/--theirs берёт стадию в рабочее дерево; add снимает конфликт.
            try await executor.run(["checkout", stage == .ours ? "--ours" : "--theirs"] + pathspec)
            try await executor.run(["add"] + pathspec)
        case .delete:
            // -f: у конфликтного файла рабочее дерево отличается от индекса по определению.
            try await executor.run(["rm", "-q", "-f", "--ignore-unmatch"] + pathspec)
        case .markResolved:
            // -A: файл, которого нет в рабочем дереве, записывается удалённым.
            try await executor.run(["add", "-A"] + pathspec)
        }
    }

    public func inProgressOperationDetails() async throws -> InProgressOperationDetails {
        let operation = try await inProgressOperation()
        switch operation {
        case .none:
            return InProgressOperationDetails(operation: .none)
        case .merge:
            return InProgressOperationDetails(operation: .merge, target: try await summary(of: "MERGE_HEAD"))
        case .rebase:
            let files = try await gitPaths(["rebase-merge/head-name", "rebase-apply/head-name", "rebase-merge/onto", "rebase-apply/onto"])
            let headName = Self.firstLine(files[0]) ?? Self.firstLine(files[1])
            let onto = Self.firstLine(files[2]) ?? Self.firstLine(files[3])
            let branch = headName.flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : nil }
            return InProgressOperationDetails(
                operation: .rebase, rebasingBranch: branch,
                target: try await onto.asyncFlatMap { try await summary(of: $0) },
                applying: try await summary(of: "REBASE_HEAD"))
        case .cherryPick:
            return InProgressOperationDetails(operation: .cherryPick, applying: try await summary(of: "CHERRY_PICK_HEAD"))
        case .revert:
            return InProgressOperationDetails(operation: .revert, applying: try await summary(of: "REVERT_HEAD"))
        }
    }

    // MARK: Внутреннее

    /// Коммит ревизии и его заголовок; ревизии нет — `nil`.
    private func summary(of revision: String) async throws -> CommitSummary? {
        let output = try await executor.run(
            ["log", "-1", "--no-walk", "--format=%H%x00%s", "--end-of-options", revision + "^{commit}", "--"],
            acceptedExitCodes: [0, 128])
        guard output.exitCode == 0 else { return nil }
        let text = output.stdout.utf8String.trimmingCharacters(in: .newlines)
        guard let separator = text.firstIndex(of: "\0") else { return nil }
        let id = String(text[..<separator])
        guard !id.isEmpty else { return nil }
        return CommitSummary(id: ObjectID(id), subject: String(text[text.index(after: separator)...]))
    }

    /// Содержимое служебных файлов git (`rev-parse --git-path`); нет файла — `nil`.
    private func gitPaths(_ names: [String]) async throws -> [String?] {
        let output = try await executor.run(["rev-parse"] + names.flatMap { ["--git-path", $0] })
        let paths = GitText.lines(output.stdout).map(\.utf8String)
        guard paths.count == names.count else {
            throw GitError(kind: .unexpectedOutput, arguments: ["rev-parse", "--git-path"], message: output.stdout.utf8String)
        }
        return paths.map { path in
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : executor.directory.appendingPathComponent(path)
            return try? String(contentsOf: url, encoding: .utf8)
        }
    }

    private static func firstLine(_ text: String?) -> String? {
        guard let line = text?.split(whereSeparator: \.isNewline).first else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension Optional {
    fileprivate func asyncFlatMap<T>(_ transform: (Wrapped) async throws -> T?) async rethrows -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
