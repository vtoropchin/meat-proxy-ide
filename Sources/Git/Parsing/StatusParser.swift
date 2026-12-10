import Core

/// Разбор `git status --porcelain=v2 --branch -z`.
enum StatusParser {
    static func parse(_ output: [UInt8]) throws -> WorkingTreeStatus {
        var branch = BranchStatus()
        var entries: [StatusEntry] = []
        var hasAheadBehind = false
        let fields = GitText.nulFields(output)
        var index = 0
        while index < fields.count {
            let field = fields[index]
            index += 1
            guard let tag = field.first else { continue }
            switch tag {
            case UInt8(ascii: "#"):
                parseHeader(field.utf8String, into: &branch, hasAheadBehind: &hasAheadBehind)
            case UInt8(ascii: "1"):
                let parts = split(field, maxParts: 9)
                guard parts.count == 9 else { throw unexpected(field) }
                let xy = Array(parts[1])
                entries.append(
                    StatusEntry(
                        path: RepoPath(parts[8].utf8String), kind: .tracked,
                        index: change(xy[0]), workTree: change(xy[1]), isSubmodule: parts[2].first == UInt8(ascii: "S")))
            case UInt8(ascii: "2"):
                let parts = split(field, maxParts: 10)
                guard parts.count == 10, index < fields.count else { throw unexpected(field) }
                let original = fields[index]
                index += 1
                let xy = Array(parts[1])
                entries.append(
                    StatusEntry(
                        path: RepoPath(parts[9].utf8String), originalPath: RepoPath(original.utf8String),
                        kind: .tracked, index: change(xy[0]), workTree: change(xy[1]),
                        isSubmodule: parts[2].first == UInt8(ascii: "S")))
            case UInt8(ascii: "u"):
                let parts = split(field, maxParts: 11)
                guard parts.count == 11, let conflict = conflictKind(parts[1].utf8String) else { throw unexpected(field) }
                entries.append(
                    StatusEntry(
                        path: RepoPath(parts[10].utf8String), kind: .conflicted(conflict),
                        isSubmodule: parts[2].first == UInt8(ascii: "S")))
            case UInt8(ascii: "?"):
                entries.append(StatusEntry(path: RepoPath(field.dropping(prefix: "? ").utf8String), kind: .untracked))
            case UInt8(ascii: "!"):
                entries.append(StatusEntry(path: RepoPath(field.dropping(prefix: "! ").utf8String), kind: .ignored))
            default:
                throw unexpected(field)
            }
        }
        if branch.upstream != nil && !hasAheadBehind {
            // Upstream задан, но ветка на remote пропала: счётчики неизвестны.
            branch.ahead = nil
            branch.behind = nil
        }
        return WorkingTreeStatus(branch: branch, entries: entries)
    }

    private static func parseHeader(_ line: String, into branch: inout BranchStatus, hasAheadBehind: inout Bool) {
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return }
        let value = parts[2]
        switch parts[1] {
        case "branch.oid":
            branch.head = value == "(initial)" ? nil : ObjectID(value)
        case "branch.head":
            branch.name = value == "(detached)" ? nil : value
        case "branch.upstream":
            branch.upstream = value
        case "branch.ab":
            let counts = value.split(separator: " ")
            if counts.count == 2 {
                branch.ahead = Int(counts[0].dropFirst())
                branch.behind = Int(counts[1].dropFirst())
                hasAheadBehind = true
            }
        default:
            break
        }
    }

    /// Делит запись на `maxParts` полей по пробелу; последнее поле (путь) может содержать пробелы.
    private static func split(_ field: [UInt8], maxParts: Int) -> [ArraySlice<UInt8>] {
        field.split(separator: UInt8(ascii: " "), maxSplits: maxParts - 1, omittingEmptySubsequences: false)
    }

    private static func change(_ code: UInt8) -> FileChange? {
        switch code {
        case UInt8(ascii: "M"): .modified
        case UInt8(ascii: "T"): .typeChanged
        case UInt8(ascii: "A"): .added
        case UInt8(ascii: "D"): .deleted
        case UInt8(ascii: "R"): .renamed
        case UInt8(ascii: "C"): .copied
        default: nil
        }
    }

    private static func conflictKind(_ xy: String) -> ConflictKind? {
        switch xy {
        case "DD": .bothDeleted
        case "AU": .addedByUs
        case "UD": .deletedByThem
        case "UA": .addedByThem
        case "DU": .deletedByUs
        case "AA": .bothAdded
        case "UU": .bothModified
        default: nil
        }
    }

    private static func unexpected(_ field: [UInt8]) -> GitError {
        GitError(kind: .unexpectedOutput, arguments: ["status"], message: "status: \(field.utf8String)")
    }
}
