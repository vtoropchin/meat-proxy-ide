/// Разбор адреса remote git без Foundation.
///
/// Поддерживает формы, которые принимает git:
/// - `https://[user[:pass]@]host[:port]/path[.git]`, `http://…`;
/// - `ssh://[user@]host[:port]/path[.git]`, `git+ssh://…`, `ssh+git://…`;
/// - `git://host[:port]/path[.git]`;
/// - scp-подобную `[user@]host:path[.git]`.
/// Локальные пути и `file://` хостингом не являются — `nil`.
public enum RemoteURLParser {
    public static func parse(_ url: String) -> RemoteLocation? {
        let text = trimmed(url)
        guard !text.isEmpty else { return nil }
        if let schemeEnd = text.firstRange(of: "://") {
            let scheme = text[..<schemeEnd.lowerBound].lowercased()
            let transport: RemoteLocation.Transport
            switch scheme {
            case "https": transport = .https
            case "http": transport = .http
            case "ssh", "git+ssh", "ssh+git": transport = .ssh
            case "git": transport = .git
            default: return nil
            }
            return parseAuthorityAndPath(String(text[schemeEnd.upperBound...]), transport: transport)
        }
        return parseSCPLike(text)
    }

    private static func parseAuthorityAndPath(_ rest: String, transport: RemoteLocation.Transport) -> RemoteLocation? {
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        var authority = Substring(rest[..<slash])
        let path = rest[slash...]
        if let at = authority.lastIndex(of: "@") {
            authority = authority[authority.index(after: at)...]
        }
        // IPv6-литерал `[::1]:port`: порт ищется только после `]`.
        let hostEnd = authority.hasPrefix("[") ? (authority.firstIndex(of: "]").map(authority.index(after:)) ?? authority.endIndex) : authority.startIndex
        var host = authority
        var port: Int?
        if let colon = authority[hostEnd...].lastIndex(of: ":") {
            let portText = authority[authority.index(after: colon)...]
            if !portText.isEmpty {
                guard let value = Int(portText), (1...65535).contains(value) else { return nil }
                port = value
            }
            host = authority[..<colon]
        }
        return location(transport: transport, host: host, port: port, path: path)
    }

    private static func parseSCPLike(_ text: String) -> RemoteLocation? {
        // Локальный путь: `/x`, `./x`, `../x`, `~/x`; у scp-формы до `:` нет `/`.
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let head = text[..<colon]
        guard !head.contains("/"), !head.isEmpty else { return nil }
        var host = head
        if let at = host.lastIndex(of: "@") {
            host = host[host.index(after: at)...]
        }
        return location(transport: .ssh, host: host, port: nil, path: text[text.index(after: colon)...])
    }

    private static func location(
        transport: RemoteLocation.Transport, host: Substring, port: Int?, path: Substring
    ) -> RemoteLocation? {
        let hostName = host.lowercased()
        guard !hostName.isEmpty, hostName.allSatisfy(isHostCharacter) else { return nil }
        var segments = path.split(separator: "/").map(String.init)
        // `~user/repo` — домашний каталог на ssh-сервере, не проект хостинга.
        guard let first = segments.first, !first.hasPrefix("~") else { return nil }
        if var last = segments.popLast() {
            if last.hasSuffix(".git") { last.removeLast(4) }
            if !last.isEmpty { segments.append(last) }
        }
        guard segments.count >= 2, !segments.contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return RemoteLocation(
            transport: transport, host: hostName, port: port, projectPath: segments.joined(separator: "/"))
    }

    private static func isHostCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "-._[]:".contains(character))
    }

    private static func trimmed(_ text: String) -> String {
        var scalars = Substring(text)
        while let first = scalars.first, first.isWhitespace { scalars.removeFirst() }
        while let last = scalars.last, last.isWhitespace || last == "/" { scalars.removeLast() }
        return String(scalars)
    }
}
