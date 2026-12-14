import Foundation

/// Куда ведёт ссылка (или адрес картинки) в документе Markdown.
public enum MarkdownLink: Equatable, Sendable {
    /// http, https, mailto — открывает система.
    case external(String)
    /// Файл репозитория.
    case file(RepoPath)
    /// Якорь заголовка этого же документа (без `#`).
    case anchor(String)
    /// Прочие схемы и пути вне репозитория не открываются.
    case ignored

    public init(destination: String, in document: RepoPath) {
        if destination.hasPrefix("#") {
            let anchor = String(destination.dropFirst())
            self = .anchor(anchor.removingPercentEncoding ?? anchor)
        } else if let scheme = Self.scheme(of: destination) {
            self = ["http", "https", "mailto"].contains(scheme) ? .external(destination) : .ignored
        } else if destination.hasPrefix("//") {
            self = .ignored
        } else {
            self = Self.path(destination, in: document).map(MarkdownLink.file) ?? .ignored
        }
    }

    private static func scheme(of destination: String) -> String? {
        guard let colon = destination.firstIndex(of: ":") else { return nil }
        let scheme = destination[..<colon]
        // Схема по RFC 3986; «a/b:c» — относительный путь.
        guard scheme.first?.isLetter == true,
            scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
        else { return nil }
        return scheme.lowercased()
    }

    /// Путь относительно каталога документа; ведущий `/` — от корня репозитория.
    private static func path(_ destination: String, in document: RepoPath) -> RepoPath? {
        let bare = destination.prefix { $0 != "#" && $0 != "?" }
        guard !bare.isEmpty else { return nil }
        let decoded = String(bare).removingPercentEncoding ?? String(bare)
        var components =
            decoded.hasPrefix("/") ? [] : document.rawValue.split(separator: "/").dropLast().map(String.init)
        for component in decoded.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default: components.append(String(component))
            }
        }
        return components.isEmpty ? nil : RepoPath(components.joined(separator: "/"))
    }
}

/// Якоря заголовков по правилам GitHub; повторы получают номер.
public struct MarkdownHeadingSlugs: Sendable {
    private var used: [String: Int] = [:]

    public init() {}

    public mutating func slug(for heading: String) -> String {
        let base = String(
            heading.lowercased().compactMap { character -> Character? in
                if character == " " { return "-" }
                return character.isLetter || character.isNumber || character == "-" || character == "_"
                    ? character : nil
            })
        let count = used[base, default: 0]
        used[base] = count + 1
        return count == 0 ? base : "\(base)-\(count)"
    }
}
