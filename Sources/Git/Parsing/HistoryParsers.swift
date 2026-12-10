import Core

/// Разбор `git log` с форматом `LogParser.format`.
enum LogParser {
    /// Поля коммита, каждое завершается NUL; коммиты разделены `\n`.
    static let format = "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%cn%x00%ce%x00%ct%x00%s%x00%b%x00"
    private static let fieldCount = 10

    static func parse(_ output: [UInt8]) throws -> [Commit] {
        var fields = GitText.nulFields(output)
        // Хвост после последнего коммита — перевод строки.
        if let last = fields.last, last.allSatisfy({ $0 == UInt8(ascii: "\n") }) { fields.removeLast() }
        guard fields.count % fieldCount == 0 else {
            throw GitError(kind: .unexpectedOutput, arguments: ["log"], message: "log: \(fields.count) fields")
        }
        var commits: [Commit] = []
        commits.reserveCapacity(fields.count / fieldCount)
        var index = 0
        while index < fields.count {
            var hash = fields[index]
            if hash.first == UInt8(ascii: "\n") { hash.removeFirst() }
            let f = { (offset: Int) in fields[index + offset].utf8String }
            var body = f(9)
            while body.hasSuffix("\n") { body.removeLast() }
            commits.append(
                Commit(
                    id: ObjectID(hash.utf8String),
                    parents: f(1).split(separator: " ").map { ObjectID(String($0)) },
                    author: Signature(name: f(2), email: f(3), timestamp: Int64(f(4)) ?? 0),
                    committer: Signature(name: f(5), email: f(6), timestamp: Int64(f(7)) ?? 0),
                    subject: f(8), body: body))
            index += fieldCount
        }
        return commits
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
