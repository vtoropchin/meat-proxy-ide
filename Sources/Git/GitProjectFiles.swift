import Core
import Foundation

/// Файлы проекта для поиска (⇧⇧ / ⇧⌘O): `git ls-files` — отслеживаемые и неотслеживаемые
/// без игнорируемых, без индексатора. Порядок — по алфавиту байтов пути.
extension GitRepositoryClient: ProjectFileListing {
    public func projectFiles() async throws -> [RepoPath] {
        // Три чтения параллельно, все с -z (имена без кавычек и экранирования):
        // - отслеживаемые с режимом объекта: подмодули (gitlink, 160000) — не файлы;
        //   конфликтный файл (несколько стадий индекса) встречается несколько раз;
        // - неотслеживаемые без игнорируемых: вложенный репозиторий git выводит каталогом
        //   с «/» на конце — это не файл;
        // - удалённые в рабочем дереве отслеживаемые: открыть их нельзя.
        async let cachedOutput = executor.run([
            "--no-optional-locks", "ls-files", "-z", "--cached", "--format=%(objectmode) %(path)",
        ])
        async let othersOutput = executor.run(["--no-optional-locks", "ls-files", "-z", "--others", "--exclude-standard"])
        async let deletedOutput = executor.run(["--no-optional-locks", "ls-files", "-z", "--deleted"])
        let cached = GitText.nulFields(try await cachedOutput.stdout)
        let others = GitText.nulFields(try await othersOutput.stdout)
        let deleted = Set(GitText.nulFields(try await deletedOutput.stdout).map { $0.utf8String })

        var seen = Set<String>()
        var paths: [RepoPath] = []
        paths.reserveCapacity(cached.count + others.count)
        for record in cached {
            let text = record.utf8String
            guard let space = text.firstIndex(of: " ") else { continue }
            let mode = text[..<space]
            let path = String(text[text.index(after: space)...])
            guard mode != "160000", !deleted.contains(path), seen.insert(path).inserted else { continue }
            paths.append(RepoPath(path))
        }
        for field in others {
            let path = field.utf8String
            guard !path.hasSuffix("/"), seen.insert(path).inserted else { continue }
            paths.append(RepoPath(path))
        }
        paths.sort { $0.rawValue.utf8.lexicographicallyPrecedes($1.rawValue.utf8) }
        return paths
    }
}
