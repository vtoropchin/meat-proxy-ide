import Core

/// Разбор unified diff из `git diff`/`git diff-tree -p` с префиксами `a/` и `b/`.
/// Комбинированные диффы (`diff --cc` у конфликтных файлов) пропускаются.
enum DiffParser {
    static func parse(_ output: [UInt8]) throws -> [FileDiff] {
        let lines = GitText.lines(output)
        var files: [FileDiff] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard line.hasPrefix("diff --git ") else {
                index += 1
                continue
            }
            index += 1
            var file = FileDiff(oldPath: nil, newPath: nil, change: .modified)
            let fallback = pathsFromGitHeader(line.dropping(prefix: "diff --git "))
            var sawOld = false
            var sawNew = false

            // Расширенные заголовки до первого чанка или следующего файла.
            while index < lines.count, !lines[index].hasPrefix("diff "), !lines[index].hasPrefix("@@ ") {
                let header = lines[index]
                index += 1
                if header.hasPrefix("--- ") {
                    file.oldPath = path(header.dropping(prefix: "--- "), prefix: "a/")
                    sawOld = true
                } else if header.hasPrefix("+++ ") {
                    file.newPath = path(header.dropping(prefix: "+++ "), prefix: "b/")
                    sawNew = true
                } else if header.hasPrefix("new file mode ") {
                    file.change = .added
                    file.newMode = header.dropping(prefix: "new file mode ").utf8String
                } else if header.hasPrefix("deleted file mode ") {
                    file.change = .deleted
                    file.oldMode = header.dropping(prefix: "deleted file mode ").utf8String
                } else if header.hasPrefix("old mode ") {
                    file.oldMode = header.dropping(prefix: "old mode ").utf8String
                } else if header.hasPrefix("new mode ") {
                    file.newMode = header.dropping(prefix: "new mode ").utf8String
                } else if header.hasPrefix("index ") {
                    // `index abc..def 100644` — режим не менялся.
                    let parts = header.utf8String.split(separator: " ")
                    if parts.count == 3, file.oldMode == nil, file.newMode == nil {
                        file.oldMode = String(parts[2])
                        file.newMode = String(parts[2])
                    }
                } else if header.hasPrefix("rename from ") {
                    file.change = .renamed
                    file.oldPath = RepoPath(GitText.unquotePath(header.dropping(prefix: "rename from ")).utf8String)
                } else if header.hasPrefix("rename to ") {
                    file.change = .renamed
                    file.newPath = RepoPath(GitText.unquotePath(header.dropping(prefix: "rename to ")).utf8String)
                } else if header.hasPrefix("copy from ") {
                    file.change = .copied
                    file.oldPath = RepoPath(GitText.unquotePath(header.dropping(prefix: "copy from ")).utf8String)
                } else if header.hasPrefix("copy to ") {
                    file.change = .copied
                    file.newPath = RepoPath(GitText.unquotePath(header.dropping(prefix: "copy to ")).utf8String)
                } else if header.hasPrefix("Binary files ") || header.hasPrefix("GIT binary patch") {
                    file.isBinary = true
                }
            }
            // Без `---`/`+++` (бинарный файл, только режим, пустой файл) — пути из `diff --git`.
            if !sawOld, file.oldPath == nil, file.change != .added { file.oldPath = fallback?.old }
            if !sawNew, file.newPath == nil, file.change != .deleted { file.newPath = fallback?.new }

            while index < lines.count, lines[index].hasPrefix("@@ ") {
                let (hunk, next) = try parseHunk(lines, at: index)
                file.hunks.append(hunk)
                index = next
            }
            files.append(file)
        }
        return files
    }

    /// Чанк начиная с заголовка `@@`; конец — по счётчикам строк из заголовка.
    private static func parseHunk(_ lines: [[UInt8]], at start: Int) throws -> (DiffHunk, Int) {
        let header = lines[start].utf8String
        guard let ranges = parseHunkHeader(header) else {
            throw GitError(kind: .unexpectedOutput, arguments: ["diff"], message: "hunk header: \(header)")
        }
        var hunk = DiffHunk(
            oldStart: ranges.oldStart, oldCount: ranges.oldCount, newStart: ranges.newStart,
            newCount: ranges.newCount, section: ranges.section, lines: [])
        var oldRemaining = ranges.oldCount
        var newRemaining = ranges.newCount
        var oldLine = ranges.oldCount == 0 ? ranges.oldStart + 1 : ranges.oldStart
        var newLine = ranges.newCount == 0 ? ranges.newStart + 1 : ranges.newStart
        var index = start + 1
        while index < lines.count {
            let line = lines[index]
            if line.first == UInt8(ascii: "\\") {
                // `\ No newline at end of file` относится к предыдущей строке.
                if !hunk.lines.isEmpty { hunk.lines[hunk.lines.count - 1].missingNewline = true }
                index += 1
                continue
            }
            guard oldRemaining > 0 || newRemaining > 0 else { break }
            let content = line.isEmpty ? [] : Array(line.dropFirst())
            switch line.first {
            case UInt8(ascii: "+"):
                guard newRemaining > 0 else { throw malformed(header) }
                hunk.lines.append(DiffLine(kind: .added, bytes: content, newLine: newLine))
                newLine += 1
                newRemaining -= 1
            case UInt8(ascii: "-"):
                guard oldRemaining > 0 else { throw malformed(header) }
                hunk.lines.append(DiffLine(kind: .removed, bytes: content, oldLine: oldLine))
                oldLine += 1
                oldRemaining -= 1
            case UInt8(ascii: " "), nil:
                guard oldRemaining > 0, newRemaining > 0 else { throw malformed(header) }
                hunk.lines.append(DiffLine(kind: .context, bytes: content, oldLine: oldLine, newLine: newLine))
                oldLine += 1
                newLine += 1
                oldRemaining -= 1
                newRemaining -= 1
            default:
                throw malformed(header)
            }
            index += 1
        }
        guard oldRemaining == 0, newRemaining == 0 else { throw malformed(header) }
        return (hunk, index)
    }

    struct HunkRanges: Equatable {
        var oldStart: Int
        var oldCount: Int
        var newStart: Int
        var newCount: Int
        var section: String
    }

    /// `@@ -1,5 +1,6 @@ func name()`; пропущенный счётчик равен 1.
    static func parseHunkHeader(_ header: String) -> HunkRanges? {
        guard header.hasPrefix("@@ -") else { return nil }
        let rest = header.dropFirst(3)
        guard let close = rest.range(of: " @@") else { return nil }
        let ranges = rest[..<close.lowerBound].split(separator: " ")
        guard ranges.count == 2, ranges[0].hasPrefix("-"), ranges[1].hasPrefix("+"),
            let old = parseRange(ranges[0].dropFirst()), let new = parseRange(ranges[1].dropFirst())
        else { return nil }
        var section = String(rest[close.upperBound...])
        if section.hasPrefix(" ") { section.removeFirst() }
        return HunkRanges(oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1, section: section)
    }

    private static func parseRange(_ text: Substring) -> (Int, Int)? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard let start = Int(parts[0]) else { return nil }
        if parts.count == 1 { return (start, 1) }
        guard parts.count == 2, let count = Int(parts[1]) else { return nil }
        return (start, count)
    }

    /// Путь из `---`/`+++`: `/dev/null` — нет файла; иначе без префикса `a/`/`b/`.
    /// Хвостовой таб (git добавляет его к именам с пробелами) отрезается.
    private static func path(_ raw: [UInt8], prefix: String) -> RepoPath? {
        var bytes = raw
        if bytes.first != UInt8(ascii: "\""), bytes.last == UInt8(ascii: "\t") { bytes.removeLast() }
        bytes = GitText.unquotePath(bytes)
        if bytes == Array("/dev/null".utf8) { return nil }
        if bytes.hasPrefix(prefix) { bytes = bytes.dropping(prefix: prefix) }
        return RepoPath(bytes.utf8String)
    }

    /// Пути из `diff --git a/x b/y`. Без кавычек имя неоднозначно при пробелах; надёжно
    /// разбирается случай одинаковых путей (`a/P b/P`), которого достаточно для запасного пути.
    private static func pathsFromGitHeader(_ rest: [UInt8]) -> (old: RepoPath, new: RepoPath)? {
        if rest.first == UInt8(ascii: "\"") {
            // `"a/x" "b/y"` или `"a/x" b/y`.
            var index = 1
            while index < rest.count {
                if rest[index] == UInt8(ascii: "\\") {
                    index += 2
                    continue
                }
                if rest[index] == UInt8(ascii: "\"") { break }
                index += 1
            }
            guard index + 2 < rest.count else { return nil }
            let old = GitText.unquotePath(Array(rest[...index])).dropping(prefix: "a/")
            let new = GitText.unquotePath(Array(rest[(index + 2)...])).dropping(prefix: "b/")
            return (RepoPath(old.utf8String), RepoPath(new.utf8String))
        }
        // `a/P b/P`: длина 2 + n + 3 + n.
        guard rest.count >= 5, (rest.count - 5) % 2 == 0 else { return nil }
        let n = (rest.count - 5) / 2
        let old = Array(rest[2..<(2 + n)])
        let new = Array(rest[(5 + n)...])
        guard rest.hasPrefix("a/"), old == new else { return nil }
        return (RepoPath(old.utf8String), RepoPath(new.utf8String))
    }

    private static func malformed(_ header: String) -> GitError {
        GitError(kind: .unexpectedOutput, arguments: ["diff"], message: "malformed hunk: \(header)")
    }
}
