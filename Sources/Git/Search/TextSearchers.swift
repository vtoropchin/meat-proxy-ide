import Core
import Foundation

/// Поиск по содержимому файлов проекта (`TextSearching`): ripgrep, если он установлен,
/// иначе `git grep`. Расположение rg ищется один раз — по PATH login-оболочки и в каталогах
/// Homebrew.
public struct ProjectTextSearcher: TextSearching {
    private let git: GitGrepSearcher
    private let ripgrep: RipgrepLocator

    public init(root: RepositoryRoot, gitExecutableURL: URL = GitCLI.defaultExecutableURL, environment: GitEnvironment) {
        git = GitGrepSearcher(root: root, executableURL: gitExecutableURL, environment: environment)
        ripgrep = RipgrepLocator(environment: environment)
    }

    public func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        let git = git
        let ripgrep = ripgrep
        return SearchStream.relay { continuation in
            if let executable = await ripgrep.executable() {
                let searcher = RipgrepSearcher(root: git.root, executableURL: executable, environment: git.environment)
                try await SearchStream.forward(searcher.search(query), to: continuation)
            } else {
                try await SearchStream.forward(git.search(query), to: continuation)
            }
        }
    }
}

/// Поиск `git grep`: отслеживаемые и неигнорируемые неотслеживаемые файлы рабочего дерева.
/// Регулярные выражения — PCRE (`-P`), без поддержки PCRE в сборке git — ERE (`-E`).
public struct GitGrepSearcher: TextSearching {
    public let root: RepositoryRoot
    let executableURL: URL
    let environment: GitEnvironment

    public init(root: RepositoryRoot, executableURL: URL = GitCLI.defaultExecutableURL, environment: GitEnvironment) {
        self.root = root
        self.executableURL = executableURL
        self.environment = environment
    }

    public func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        let searcher = self
        return SearchStream.relay { continuation in
            let environment = await searcher.environment.resolved()
            let highlighter = MatchHighlighter(query)
            var dialect = GitGrepArguments.Dialect.perl
            while true {
                var found = false
                var retryWithERE = false
                let events = LineStreamProcess.run(
                    executable: searcher.executableURL, arguments: GitGrepArguments.make(query, dialect: dialect),
                    directory: URL(fileURLWithPath: searcher.root.path), environment: environment)
                for try await event in events {
                    switch event {
                    case .lines(let lines):
                        let matches = lines.compactMap { GitGrepOutput.match($0, highlighter: highlighter) }
                        found = found || !matches.isEmpty
                        if !matches.isEmpty { continuation.yield(matches) }
                    case .exit(let code, let stderr):
                        // 1 — совпадений нет.
                        guard code != 0, code != 1 else { break }
                        let message = GitGrepOutput.errorMessage(stderr)
                        if dialect == .perl, !found, GitGrepOutput.lacksPCRE(message) {
                            retryWithERE = true
                        } else {
                            throw TextSearchError(message: message)
                        }
                    }
                }
                guard retryWithERE else { return }
                dialect = .extended
            }
        }
    }
}

/// Поиск ripgrep (`rg --json`): соблюдает .gitignore, смотрит скрытые файлы, кроме `.git`.
public struct RipgrepSearcher: TextSearching {
    public let root: RepositoryRoot
    let executableURL: URL
    let environment: GitEnvironment

    public init(root: RepositoryRoot, executableURL: URL, environment: GitEnvironment) {
        self.root = root
        self.executableURL = executableURL
        self.environment = environment
    }

    public func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        let searcher = self
        return SearchStream.relay { continuation in
            let environment = await searcher.environment.baseEnvironment()
            let events = LineStreamProcess.run(
                executable: searcher.executableURL, arguments: RipgrepArguments.make(query),
                directory: URL(fileURLWithPath: searcher.root.path), environment: environment)
            for try await event in events {
                switch event {
                case .lines(let lines):
                    let matches = lines.compactMap(RipgrepOutput.match)
                    if !matches.isEmpty { continuation.yield(matches) }
                case .exit(let code, let stderr):
                    // 1 — совпадений нет; 2 без сообщения — нечитаемые файлы (сообщения подавлены).
                    let message = GitGrepOutput.errorMessage(stderr)
                    guard code != 0, code != 1, !message.isEmpty else { return }
                    throw TextSearchError(message: message)
                }
            }
        }
    }
}

// MARK: - Аргументы

enum GitGrepArguments {
    enum Dialect: Equatable {
        case perl
        case extended
    }

    static func make(_ query: TextSearchQuery, dialect: Dialect) -> [String] {
        var arguments = [
            // submodule.recurse=true включил бы --recurse-submodules, несовместимый с --untracked.
            "--no-optional-locks", "-c", "submodule.recurse=false",
            "grep", "--untracked", "-I", "-n", "--column", "-z", "--no-color", "--full-name",
        ]
        if query.isWholeWord { arguments.append("-w") }
        let pattern: String
        switch (query.isRegex, query.isCaseSensitive) {
        case (false, true):
            arguments.append("-F")
            pattern = query.pattern
        case (false, false):
            // `-i` и `-P` у git grep (Apple Git) на плотных совпадениях медленнее на порядки
            // (22 МБ: минуты против долей секунды), поэтому регистр раскрывается в ERE.
            arguments.append("-E")
            pattern = caseFoldedLiteral(query.pattern, dialect: .extended)
        case (true, let caseSensitive):
            if !caseSensitive { arguments.append("-i") }
            arguments.append(dialect == .perl ? "-P" : "-E")
            pattern = query.pattern
        }
        arguments += ["-e", pattern, "--"]
        // Шаблон имени подходит и к файлу, и к каталогу на любой глубине (как глоб у rg):
        // `!*Tests*` исключает и каталоги `*Tests*` со всем содержимым.
        arguments += query.fileMask.patterns.flatMap { pattern -> [String] in
            let magic = pattern.isExcluded ? ":(glob,exclude)" : ":(glob)"
            if pattern.isPathPattern { return [magic + trimmingLeadingSlash(pattern.glob)] }
            return [magic + "**/" + pattern.glob, magic + "**/" + pattern.glob + "/**"]
        }
        return arguments
    }

    /// Буквальный текст как выражение ERE/PCRE без учёта регистра: `aБ.` → `[aA](?:б|Б)\.`.
    /// Не-ASCII буквы — альтернативой: без UTF-режима класс сравнивал бы отдельные байты.
    static func caseFoldedLiteral(_ text: String, dialect: Dialect) -> String {
        let group = dialect == .perl ? "(?:" : "("
        var result = ""
        for character in text {
            let lower = String(character).lowercased()
            let upper = String(character).uppercased()
            if lower != upper, lower.count == 1, upper.count == 1 {
                result += character.isASCII ? "[\(lower)\(upper)]" : "\(group)\(lower)|\(upper))"
            } else if character.isASCII, #"\.^$|()[]{}*+?"#.contains(character) {
                result += "\\" + String(character)
            } else {
                result += String(character)
            }
        }
        return result
    }

    static func trimmingLeadingSlash(_ glob: String) -> String {
        String(glob.drop { $0 == "/" })
    }
}

enum RipgrepArguments {
    static func make(_ query: TextSearchQuery) -> [String] {
        var arguments = ["--json", "--no-config", "--no-messages", "--hidden"]
        arguments.append(query.isCaseSensitive ? "--case-sensitive" : "--ignore-case")
        if query.isWholeWord { arguments.append("--word-regexp") }
        if !query.isRegex { arguments.append("--fixed-strings") }
        // Включения раньше исключений: у rg побеждает последний подходящий шаблон.
        let patterns = query.fileMask.patterns
        for pattern in patterns where !pattern.isExcluded {
            arguments += ["--glob", rgGlob(pattern)]
        }
        for pattern in patterns where pattern.isExcluded {
            arguments += ["--glob", "!" + rgGlob(pattern)]
        }
        arguments += ["--glob", "!.git", "-e", query.pattern, "--", "."]
        return arguments
    }

    /// Шаблон пути якорится в корне (`/`), шаблон имени подходит на любой глубине.
    private static func rgGlob(_ pattern: FileMask.Pattern) -> String {
        pattern.isPathPattern ? "/" + GitGrepArguments.trimmingLeadingSlash(pattern.glob) : pattern.glob
    }
}

// MARK: - Разбор вывода

enum GitGrepOutput {
    /// Строка `git grep -n --column -z`: `путь\0строка\0колонка\0текст`.
    static func match(_ line: [UInt8], highlighter: MatchHighlighter) -> TextSearchMatch? {
        let fields = line.split(separator: 0, maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4,
              let number = Int(String(decoding: fields[1], as: UTF8.self)),
              let column = Int(String(decoding: fields[2], as: UTF8.self))
        else { return nil }
        let path = RepoPath(String(decoding: fields[0], as: UTF8.self))
        let textBytes = Array(fields[3])
        let text = String(decoding: textBytes, as: UTF8.self)
        // Колонка git — байт первого совпадения (с единицы) → UTF-16.
        let byteOffset = min(max(column - 1, 0), textBytes.count)
        let firstMatch = String(decoding: textBytes[..<byteOffset], as: UTF8.self).utf16.count
        let ranges = highlighter.ranges(in: text, fallbackStart: firstMatch)
        return TextSearchMatch(path: path, line: number, lineText: text, ranges: ranges)
    }

    static func errorMessage(_ stderr: [UInt8]) -> String {
        let text = String(decoding: stderr, as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map { line -> String in
            var line = String(line)
            for prefix in ["fatal: ", "error: ", "rg: "] where line.hasPrefix(prefix) {
                line.removeFirst(prefix.count)
            }
            return line
        }
        return lines.filter { !$0.isEmpty }.prefix(6).joined(separator: "\n")
    }

    /// git собран без PCRE: `-P` недоступен.
    static func lacksPCRE(_ message: String) -> Bool {
        message.contains("Perl-compatible") || message.contains("USE_LIBPCRE")
    }
}

enum RipgrepOutput {
    private struct Message: Decodable {
        var type: String
        var data: Payload?
    }

    private struct Payload: Decodable {
        var path: Text?
        var lines: Text?
        var line_number: Int?
        var submatches: [Submatch]?
    }

    private struct Text: Decodable {
        var text: String?
        var bytes: String?

        var value: [UInt8]? {
            if let text { return Array(text.utf8) }
            if let bytes, let data = Data(base64Encoded: bytes) { return [UInt8](data) }
            return nil
        }
    }

    private struct Submatch: Decodable {
        var start: Int
        var end: Int
    }

    private static let matchPrefix = Array(#"{"type":"match""#.utf8)

    /// Строка `rg --json` типа `match`; остальные сообщения (begin, end, summary) — `nil`.
    static func match(_ line: [UInt8]) -> TextSearchMatch? {
        guard line.starts(with: matchPrefix),
              let message = try? JSONDecoder().decode(Message.self, from: Data(line)),
              message.type == "match", let data = message.data,
              let pathBytes = data.path?.value, let lineBytes = data.lines?.value, let number = data.line_number
        else { return nil }
        var path = String(decoding: pathBytes, as: UTF8.self)
        if path.hasPrefix("./") { path.removeFirst(2) }
        var textBytes = lineBytes
        while let last = textBytes.last, last == 0x0A || last == 0x0D { textBytes.removeLast() }
        let text = String(decoding: textBytes, as: UTF8.self)
        // Смещения rg — байты строки → UTF-16, одним проходом.
        let submatches = (data.submatches ?? []).prefix(MatchHighlighter.rangeLimit)
        let offsets = UTF16Offsets.convert(
            byteOffsets: submatches.flatMap { [$0.start, $0.end] }, in: textBytes)
        let ranges = submatches.indices.map { index in
            let position = (index - submatches.startIndex) * 2
            return offsets[position]..<offsets[position + 1]
        }
        return TextSearchMatch(path: RepoPath(path), line: number, lineText: text, ranges: ranges)
    }
}

/// Перевод байтовых смещений UTF-8 строки в смещения UTF-16 за один проход по строке.
enum UTF16Offsets {
    static func convert(byteOffsets: [Int], in bytes: [UInt8]) -> [Int] {
        let order = byteOffsets.indices.sorted { byteOffsets[$0] < byteOffsets[$1] }
        var result = [Int](repeating: 0, count: byteOffsets.count)
        var byte = 0
        var utf16 = 0
        for index in order {
            let target = min(max(byteOffsets[index], 0), bytes.count)
            while byte < target {
                let lead = bytes[byte]
                // Длина последовательности по ведущему байту; продолжения без ведущего — по одному.
                let length = lead < 0x80 ? 1 : lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
                utf16 += length == 4 ? 2 : 1
                byte += length
            }
            result[index] = utf16
        }
        return result
    }
}

/// Отметки совпадений в строке для `git grep` (он сообщает только колонку первого):
/// то же выражение средствами ICU. Не совпало (иной диалект) — отметка в колонке git.
struct MatchHighlighter: Sendable {
    private let regex: NSRegularExpression?
    private let literalLength: Int?

    init(_ query: TextSearchQuery) {
        var pattern = query.isRegex ? query.pattern : NSRegularExpression.escapedPattern(for: query.pattern)
        if query.isWholeWord { pattern = #"(?<!\w)(?:"# + pattern + #")(?!\w)"# }
        regex = try? NSRegularExpression(
            pattern: pattern, options: query.isCaseSensitive ? [] : [.caseInsensitive])
        literalLength = query.isRegex ? nil : query.pattern.utf16.count
    }

    /// Больше отметок в одной строке не нужно: превью — 240 знаков.
    static let rangeLimit = 100

    func ranges(in text: String, fallbackStart: Int) -> [Range<Int>] {
        if let regex {
            var found: [Range<Int>] = []
            regex.enumerateMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                result, _, stop in
                if let range = result.flatMap({ Range($0.range) }), !range.isEmpty { found.append(range) }
                if found.count >= Self.rangeLimit { stop.pointee = true }
            }
            if !found.isEmpty { return found }
        }
        return [fallbackStart..<(fallbackStart + max(literalLength ?? 1, 1))]
    }
}

// MARK: - Потоки

enum SearchStream {
    /// Поток, который наполняет асинхронная работа; прекращение чтения отменяет её.
    static func relay(
        _ work: @escaping @Sendable (AsyncThrowingStream<[TextSearchMatch], any Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await work(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error is CancellationError ? nil : mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func forward(
        _ stream: AsyncThrowingStream<[TextSearchMatch], any Error>,
        to continuation: AsyncThrowingStream<[TextSearchMatch], any Error>.Continuation
    ) async throws {
        for try await batch in stream { continuation.yield(batch) }
    }

    private static func mapped(_ error: any Error) -> any Error {
        if error is TextSearchError { return error }
        if case ProcessRunner.Failure.launchFailed(let message) = error {
            return TextSearchError(message: String(localized: "Could not start the search: \(message)", table: "Core", comment: "Find in Files error; %@ is the reason"))
        }
        return TextSearchError(message: String(describing: error))
    }
}

/// Расположение ripgrep: один раз на поисковик окна.
final class RipgrepLocator: Sendable {
    private let environment: GitEnvironment
    private let cache = RipgrepCache()

    init(environment: GitEnvironment) {
        self.environment = environment
    }

    func executable() async -> URL? {
        await cache.value {
            let path = await self.environment.baseEnvironment()["PATH"] ?? ""
            return Self.find(inPath: path)
        }
    }

    static func find(inPath path: String) -> URL? {
        let directories = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        for directory in directories where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("rg")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

private actor RipgrepCache {
    private var resolved: URL??

    func value(_ compute: @Sendable () async -> URL?) async -> URL? {
        if let resolved { return resolved }
        let url = await compute()
        resolved = .some(url)
        return url
    }
}
