import Core
import Foundation

/// Find in Files в папке без git (порт `TextSearching`): построчный поиск по файлам обхода
/// `DiskProjectFileListing`. Бинарные (NUL в начале) и большие файлы не просматриваются,
/// `.gitignore` не применяется. Регулярные выражения — ICU (`NSRegularExpression`).
public struct DiskTextSearcher: TextSearching {
    public let root: RepositoryRoot
    let listing: DiskProjectFileListing
    let maxFileBytes: Int

    public static let defaultMaxFileBytes = 5 * 1024 * 1024
    /// Больше отметок в одной строке не нужно: превью — 240 знаков.
    static let rangeLimit = 100
    static let binaryProbeBytes = 8192

    public init(
        root: RepositoryRoot, limit: Int = DiskProjectFileListing.defaultLimit,
        maxFileBytes: Int = DiskTextSearcher.defaultMaxFileBytes
    ) {
        self.root = root
        listing = DiskProjectFileListing(root: root, limit: limit)
        self.maxFileBytes = maxFileBytes
    }

    public func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        AsyncThrowingStream { continuation in
            guard !query.isEmpty else { return continuation.finish() }
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let regex = try Self.expression(for: query)
                    let mask = try CompiledFileMask(query.fileMask)
                    let paths: [RepoPath]
                    do {
                        paths = try await listing.projectFiles()
                    } catch is CancellationError {
                        return continuation.finish()
                    } catch {
                        throw TextSearchError(message: String(localized: "Could not read the folder: \(error.localizedDescription)", table: "Core", comment: "Find in Files error; %@ is the system reason"))
                    }
                    for path in paths where mask.includes(path.rawValue) {
                        try Task.checkCancellation()
                        let matches = autoreleasepool { matches(in: path, regex: regex) }
                        if !matches.isEmpty { continuation.yield(matches) }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func expression(for query: TextSearchQuery) throws(TextSearchError) -> NSRegularExpression {
        var pattern = query.isRegex ? query.pattern : NSRegularExpression.escapedPattern(for: query.pattern)
        if query.isWholeWord { pattern = #"(?<!\w)(?:"# + pattern + #")(?!\w)"# }
        do {
            return try NSRegularExpression(pattern: pattern, options: query.isCaseSensitive ? [] : [.caseInsensitive])
        } catch {
            throw TextSearchError(message: String(localized: "Invalid regular expression: \(query.pattern)", table: "Core", comment: "Find in Files error; %@ is the pattern"))
        }
    }

    private func matches(in path: RepoPath, regex: NSRegularExpression) -> [TextSearchMatch] {
        let url = URL(fileURLWithPath: root.path, isDirectory: true).appendingPathComponent(path.rawValue)
        // Размер — у цели ссылки; FIFO и устройства не читаются.
        let target = url.resolvingSymlinksInPath()
        guard let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxFileBytes,
            let data = try? Data(contentsOf: target), !data.prefix(Self.binaryProbeBytes).contains(0)
        else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var found: [TextSearchMatch] = []
        var number = 0
        for rawLine in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            number += 1
            if Task.isCancelled { break }
            var bytes = rawLine
            if bytes.last == 0x0D { bytes = bytes.dropLast() }
            guard let line = String(bytes) else { continue }
            var ranges: [Range<Int>] = []
            regex.enumerateMatches(in: line, range: NSRange(location: 0, length: line.utf16.count)) {
                result, _, stop in
                if let range = result.flatMap({ Range($0.range) }), !range.isEmpty { ranges.append(range) }
                if ranges.count >= Self.rangeLimit { stop.pointee = true }
            }
            if !ranges.isEmpty {
                found.append(TextSearchMatch(path: path, line: number, lineText: line, ranges: ranges))
            }
        }
        // Текст, оборвавшийся переводом строки, даёт пустую последнюю «строку» без совпадений.
        return found
    }
}

/// Маска файлов (`FileMask`), переведённая в регулярные выражения по правилам `FileMask`:
/// шаблон без `/` сравнивается с именем файла или любого каталога пути, с `/` — с путём от корня
/// (каталог — со всем содержимым).
struct CompiledFileMask {
    private let included: [NSRegularExpression]
    private let excluded: [NSRegularExpression]

    init(_ mask: FileMask) throws(TextSearchError) {
        var included: [NSRegularExpression] = []
        var excluded: [NSRegularExpression] = []
        for pattern in mask.patterns {
            let body = Self.translate(String(pattern.glob.drop { $0 == "/" }.reversed().drop { $0 == "/" }.reversed()))
            let anchored = pattern.isPathPattern ? "^" + body + "(?:/.*)?$" : "(?:^|/)" + body + "(?:/.*)?$"
            guard let regex = try? NSRegularExpression(pattern: anchored) else {
                throw TextSearchError(message: String(localized: "Invalid file mask: \(pattern.glob)", table: "Core", comment: "Find in Files error; %@ is the glob"))
            }
            if pattern.isExcluded { excluded.append(regex) } else { included.append(regex) }
        }
        self.included = included
        self.excluded = excluded
    }

    func includes(_ path: String) -> Bool {
        func matches(_ regex: NSRegularExpression) -> Bool {
            regex.firstMatch(in: path, range: NSRange(location: 0, length: path.utf16.count)) != nil
        }
        if excluded.contains(where: matches) { return false }
        return included.isEmpty || included.contains(where: matches)
    }

    static func translate(_ glob: String) -> String {
        var result = ""
        var rest = Substring(glob)
        while let character = rest.first {
            if rest.hasPrefix("**/") {
                result += "(?:[^/]*/)*"
                rest = rest.dropFirst(3)
            } else if rest.hasPrefix("**") {
                result += ".*"
                rest = rest.dropFirst(2)
            } else {
                switch character {
                case "*": result += "[^/]*"
                case "?": result += "[^/]"
                default: result += NSRegularExpression.escapedPattern(for: String(character))
                }
                rest = rest.dropFirst()
            }
        }
        return result
    }
}
