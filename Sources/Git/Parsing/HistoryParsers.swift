import Core

/// Разбор `git log` с форматом `LogParser.format`.
enum LogParser {
    /// Поля коммита, каждое завершается NUL; коммиты разделены `\n`. `%s` — заголовок git
    /// (строки первого абзаца склеены пробелом), `%B` — сырое сообщение: из него берётся
    /// только многострочный первый абзац (`Commit.subjectParagraph`).
    static let format = "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%cn%x00%ce%x00%ct%x00%s%x00%b%x00%B%x00"
    private static let fieldCount = 11

    /// Разбор без промежуточных массивов полей (на 100 000 коммитов это сотни тысяч копий),
    /// с общими строками для повторяющихся значений: хеш родителя и хеш самого коммита, имена
    /// и почты авторов — одна строка на значение, а не по копии на коммит (бюджет памяти лога).
    static func parse(_ output: [UInt8]) throws -> [Commit] {
        var commits: [Commit] = []
        var pool = StringPool()
        var fields: [Range<Int>] = []
        fields.reserveCapacity(fieldCount)
        var fieldCountSeen = 0
        try output.withUnsafeBufferPointer { buffer in
            func string(_ range: Range<Int>) -> String {
                String(decoding: UnsafeBufferPointer(rebasing: buffer[range]), as: UTF8.self)
            }
            var start = 0
            for index in 0..<buffer.count where buffer[index] == 0 {
                var range = start..<index
                start = index + 1
                fieldCountSeen += 1
                // Коммиты разделены `\n`: он стоит в начале хеша следующего коммита.
                if fields.isEmpty, range.lowerBound < range.upperBound, buffer[range.lowerBound] == UInt8(ascii: "\n") {
                    range = (range.lowerBound + 1)..<range.upperBound
                }
                fields.append(range)
                guard fields.count == fieldCount else { continue }
                var body = string(fields[9])
                while body.hasSuffix("\n") { body.removeLast() }
                let parents = buffer[fields[1]].split(separator: UInt8(ascii: " ")).map {
                    ObjectID(pool.intern(String(decoding: UnsafeBufferPointer(rebasing: $0), as: UTF8.self)))
                }
                commits.append(
                    Commit(
                        id: ObjectID(pool.intern(string(fields[0]))),
                        parents: parents,
                        author: Signature(
                            name: pool.intern(string(fields[2])), email: pool.intern(string(fields[3])),
                            timestamp: Int64(string(fields[4])) ?? 0),
                        committer: Signature(
                            name: pool.intern(string(fields[5])), email: pool.intern(string(fields[6])),
                            timestamp: Int64(string(fields[7])) ?? 0),
                        subject: string(fields[8]), body: body,
                        subjectParagraph: subjectParagraph(UnsafeBufferPointer(rebasing: buffer[fields[10]]))))
                fields.removeAll(keepingCapacity: true)
            }
            // Хвост после последнего NUL — только перевод строки; иначе это неполное поле.
            let tail = buffer[start...]
            if !tail.allSatisfy({ $0 == UInt8(ascii: "\n") }) { fieldCountSeen += 1 }
        }
        guard fields.isEmpty, fieldCountSeen % fieldCount == 0 else {
            throw GitError(kind: .unexpectedOutput, arguments: ["log"], message: "log: \(fieldCountSeen) fields")
        }
        return commits
    }
}

extension LogParser {
    /// Первый абзац сырого сообщения (`%B`), если в нём больше одной строки; иначе `nil`.
    /// Ведущие пустые строки пропускаются, конец абзаца — пустая (из пробелов) строка, как у
    /// git; пробелы в конце строк обрезаются. Однострочный абзац не создаёт строку.
    static func subjectParagraph(_ raw: UnsafeBufferPointer<UInt8>) -> String? {
        let newline = UInt8(ascii: "\n")
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
        /// Строки `[start, end)` без `\n`.
        var lines: [Range<Int>] = []
        var start = 0
        while start < raw.count {
            let end = raw[start...].firstIndex(of: newline) ?? raw.count
            var trimmed = end
            while trimmed > start, isSpace(raw[trimmed - 1]) { trimmed -= 1 }
            if trimmed == start {
                if !lines.isEmpty { break }
            } else {
                lines.append(start..<trimmed)
                // Обычный случай — однострочный заголовок: дальше не читаем.
                if lines.count == 1, end < raw.count {
                    let next = end + 1
                    let nextEnd = raw[next...].firstIndex(of: newline) ?? raw.count
                    if raw[next..<nextEnd].allSatisfy(isSpace) { return nil }
                }
            }
            start = end + 1
        }
        guard lines.count > 1 else { return nil }
        return lines.map { String(decoding: UnsafeBufferPointer(rebasing: raw[$0]), as: UTF8.self) }
            .joined(separator: "\n")
    }
}

/// Общие строки для повторяющихся значений при разборе: равная строка берётся из пула.
struct StringPool {
    private var strings: Set<String> = []

    mutating func intern(_ string: String) -> String {
        if let existing = strings.firstIndex(of: string) { return strings[existing] }
        strings.insert(string)
        return string
    }
}

/// Разбор `git for-each-ref` с форматом `RefParser.format`.
enum RefParser {
    static let format =
        "--format=%(refname)%00%(objectname)%00%(*objectname)%00%(upstream)%00%(upstream:track,nobracket)%00%(HEAD)%00%(symref)"

    static func parse(_ output: [UInt8]) throws -> [Ref] {
        try GitText.lines(output).compactMap { line in
            let parts = line.split(separator: 0, omittingEmptySubsequences: false).map(\.utf8String)
            guard parts.count == 7 else {
                throw GitError(kind: .unexpectedOutput, arguments: ["for-each-ref"], message: line.utf8String)
            }
            // Символические ссылки (refs/remotes/origin/HEAD) — не ветки.
            guard parts[6].isEmpty else { return nil }
            let name = parts[0]
            let kind: Ref.Kind =
                name.hasPrefix("refs/heads/") ? .localBranch
                : name.hasPrefix("refs/remotes/") ? .remoteBranch
                : name.hasPrefix("refs/tags/") ? .tag : .other
            var ref = Ref(
                fullName: name, kind: kind, target: ObjectID(parts[1]),
                peeledTarget: parts[2].isEmpty ? nil : ObjectID(parts[2]),
                upstream: parts[3].isEmpty ? nil : parts[3], isHead: parts[5] == "*")
            if ref.upstream != nil {
                parseTrack(parts[4], into: &ref)
            }
            return ref
        }
    }

    /// `""`, `gone`, `ahead 1`, `behind 2`, `ahead 1, behind 2`.
    private static func parseTrack(_ track: String, into ref: inout Ref) {
        if track == "gone" {
            ref.upstreamGone = true
            return
        }
        ref.ahead = 0
        ref.behind = 0
        for part in track.split(separator: ",") {
            let words = part.split(separator: " ")
            guard words.count == 2, let count = Int(words[1]) else { continue }
            if words[0] == "ahead" { ref.ahead = count }
            if words[0] == "behind" { ref.behind = count }
        }
    }
}

/// Разбор `git remote -v`: `name\turl (fetch|push)`.
enum RemoteParser {
    static func parse(_ output: [UInt8]) -> [Remote] {
        var order: [String] = []
        var fetch: [String: String] = [:]
        var push: [String: String] = [:]
        for line in GitText.lines(output).map(\.utf8String) {
            let columns = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard columns.count == 2 else { continue }
            let name = columns[0]
            var rest = columns[1]
            let isPush = rest.hasSuffix(" (push)")
            if let space = rest.lastIndex(of: " "), rest.hasSuffix(")") {
                rest = String(rest[..<space])
            }
            if fetch[name] == nil && push[name] == nil { order.append(name) }
            if isPush { push[name] = rest } else { fetch[name] = rest }
        }
        return order.map { name in
            let fetchURL = fetch[name] ?? push[name] ?? ""
            return Remote(name: name, fetchURL: fetchURL, pushURL: push[name] ?? fetchURL)
        }
    }
}
