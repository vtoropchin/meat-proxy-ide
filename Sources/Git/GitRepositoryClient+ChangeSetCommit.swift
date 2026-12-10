import Core
import Foundation

extension GitRepositoryClient {
    /// Коммит набора изменений мимо индекса пользователя.
    ///
    /// 1. Временный индекс (`GIT_INDEX_FILE`) заполняется деревом HEAD (до первого коммита — пуст).
    /// 2. Целые файлы — `git add -A` из рабочего дерева, выбранные строки — `git apply --cached`.
    /// 3. `git commit` с временным индексом: хуки видят ровно то, что коммитится.
    /// 4. В настоящем индексе записи закоммиченных путей выравниваются с новым HEAD
    ///    (`git reset -q <HEAD> -- paths`), иначе status показал бы обратные staged-изменения.
    ///    Остальные записи индекса пользователя не меняются; при ошибке шагов 1–3 настоящий
    ///    индекс не меняется вовсе.
    public func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID {
        let indexURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxyide-commit-index-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: indexURL)
            try? FileManager.default.removeItem(at: indexURL.appendingPathExtension("lock"))
        }
        let temporary = ["GIT_INDEX_FILE": indexURL.path]

        if try await hasHead() {
            try await executor.run(["read-tree", "HEAD"], environmentOverrides: temporary)
        }
        var wholePaths: [String] = []
        for file in changes.files where file.content == .wholeFile {
            if let original = file.originalPath { wholePaths.append(original.rawValue) }
            wholePaths.append(file.path.rawValue)
        }
        if !wholePaths.isEmpty {
            try await executor.run(["add", "-A", "--"] + wholePaths, environmentOverrides: temporary)
        }
        for file in changes.files {
            guard case .patch(let patch) = file.content else { continue }
            try await executor.run(
                Self.applyArguments(for: patch), stdin: patch.bytes, environmentOverrides: temporary)
        }

        try await executor.run(Self.commitArguments(options), stdin: Array(message.utf8), environmentOverrides: temporary)
        let head = ObjectID(
            try await executor.run(["rev-parse", "--verify", "HEAD"]).stdout.utf8String
                .trimmingCharacters(in: .whitespacesAndNewlines))

        let paths = changes.paths.map(\.rawValue)
        if !paths.isEmpty {
            try await executor.run(["reset", "-q", head.hex, "--"] + paths)
        }
        return head
    }

    static func applyArguments(for patch: IndexPatch) -> [String] {
        var arguments = ["apply", "--cached", "--recount", "--whitespace=nowarn"]
        if patch.reverse { arguments.append("--reverse") }
        if patch.hasHunksWithoutContext { arguments.append("--unidiff-zero") }
        arguments.append("-")
        return arguments
    }

    static func commitArguments(_ options: CommitOptions) -> [String] {
        var arguments = ["commit", "--file=-"]
        if options.amend { arguments.append("--amend") }
        if options.signOff { arguments.append("--signoff") }
        if options.allowEmpty { arguments.append("--allow-empty") }
        if options.skipHooks { arguments.append("--no-verify") }
        return arguments
    }
}
