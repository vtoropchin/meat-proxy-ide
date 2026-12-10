import Core
import Foundation

extension GitRepositoryClient {
    /// Коммит набора изменений мимо индекса пользователя.
    ///
    /// 1. Временный индекс (`GIT_INDEX_FILE`) заполняется деревом HEAD (до первого коммита — пуст).
    /// 2. Целые файлы — `git add -A` из рабочего дерева, выбранные строки — `git apply --cached`.
    /// 3. `git commit` с временным индексом: хуки видят ровно то, что коммитится.
    /// 4. В настоящем индексе записи закоммиченных путей выравниваются с новым HEAD
    ///    (`git reset -q <HEAD>` по путям набора и всем путям, изменённым коммитом, — хук
    ///    мог добавить файлы во временный индекс), иначе status показал бы обратные
    ///    staged-изменения. Остальные записи индекса пользователя не меняются; при ошибке
    ///    шагов 1–3 настоящий индекс не меняется вовсе.
    ///
    /// После успешного `git commit` ошибок нет: коммит создан, и повтор создал бы второй.
    /// Неудачное выравнивание индекса (`index.lock` у другого процесса) оставляет в status
    /// обратные staged-изменения этих путей — их видно, пользователь может снять их сам.
    ///
    /// Пути передаются через stdin (`--pathspec-from-file`): большой набор не упирается
    /// в предел длины командной строки.
    public func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID {
        let indexURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxyide-commit-index-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: indexURL)
            try? FileManager.default.removeItem(at: indexURL.appendingPathExtension("lock"))
        }
        let temporary = ["GIT_INDEX_FILE": indexURL.path]

        let previousHead = try await currentHead()
        if previousHead != nil {
            try await executor.run(["read-tree", "HEAD"], environmentOverrides: temporary)
        }
        var wholePaths: [String] = []
        for file in changes.files where file.content == .wholeFile {
            if let original = file.originalPath { wholePaths.append(original.rawValue) }
            wholePaths.append(file.path.rawValue)
        }
        if !wholePaths.isEmpty {
            try await executor.run(
                ["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"], stdin: Self.nulSeparated(wholePaths),
                environmentOverrides: temporary)
        }
        for file in changes.files {
            guard case .patch(let patch) = file.content else { continue }
            try await executor.run(
                Self.applyArguments(for: patch), stdin: patch.bytes, environmentOverrides: temporary)
        }

        try await executor.run(Self.commitArguments(options), stdin: Array(message.utf8), environmentOverrides: temporary)

        // Коммит создан: дальше только выравнивание индекса, без ошибок наружу.
        guard let head = try? await currentHead() else {
            return ObjectID("HEAD")
        }
        var paths = changes.paths.map(\.rawValue)
        if let changed = try? await changedPaths(from: previousHead, to: head) {
            let known = Set(paths)
            paths += changed.filter { !known.contains($0) }
        }
        if !paths.isEmpty {
            let arguments = ["reset", "-q", head.hex, "--pathspec-from-file=-", "--pathspec-file-nul"]
            if (try? await executor.run(arguments, stdin: Self.nulSeparated(paths))) == nil {
                // Индекс мог быть занят мгновение (фоновый git): одна повторная попытка.
                try? await Task.sleep(for: .milliseconds(200))
                _ = try? await executor.run(arguments, stdin: Self.nulSeparated(paths))
            }
        }
        return head
    }

    /// HEAD или `nil` до первого коммита.
    private func currentHead() async throws -> ObjectID? {
        let output = try await executor.run(["rev-parse", "--verify", "-q", "HEAD"], acceptedExitCodes: [0, 1])
        guard output.exitCode == 0 else { return nil }
        return ObjectID(output.stdout.utf8String.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Пути, которые различаются в деревьях двух коммитов (без поиска переименований).
    private func changedPaths(from old: ObjectID?, to new: ObjectID) async throws -> [String] {
        let arguments = if let old {
            ["diff-tree", "-r", "-z", "--name-only", "--no-renames", "--no-commit-id", old.hex, new.hex]
        } else {
            ["ls-tree", "-r", "-z", "--name-only", new.hex]
        }
        return try await executor.run(arguments).stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func nulSeparated(_ paths: [String]) -> [UInt8] {
        paths.flatMap { Array($0.utf8) + [0] }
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
