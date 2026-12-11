import Core
import Foundation

/// Запасной путь аутентификации сетевых команд git по https: `GIT_ASKPASS` на временный
/// скрипт, который отдаёт логин/токен хостинга из переменных окружения процесса git.
///
/// Порядок git не меняется: сначала credential helper пользователя, askpass — только если
/// helper ничего не дал. Секрет не попадает в argv (ни git, ни скрипта), в файл скрипта и
/// в тексты ошибок. Скрипт отвечает только на запрос https-адреса известного ему хоста
/// (`host[:port]` из адреса remote операции); на остальное — пусто и код 1, как без askpass.
/// Временный каталог (0700) удаляется после завершения процесса git.
struct GitAskPass {
    static let hostVariable = "MEATPROXYIDE_ASKPASS_HOST_"
    static let usernameVariable = "MEATPROXYIDE_ASKPASS_USERNAME_"
    static let passwordVariable = "MEATPROXYIDE_ASKPASS_PASSWORD_"

    /// git вызывает скрипт с текстом запроса в `$1`: «Username for 'https://host': »,
    /// «Password for 'https://user@host': ». Значение печатается через printenv: в argv
    /// попадает только имя переменной.
    static let script = """
        #!/bin/sh
        # MeatProxyIDE: git askpass for HTTPS remotes; values come from the environment.
        prompt=$1
        case $prompt in
          Username*) field=USERNAME ;;
          Password*) field=PASSWORD ;;
          *) exit 1 ;;
        esac
        url=${prompt#*\\'}
        url=${url%\\'*}
        case $url in
          https://*) ;;
          *) exit 1 ;;
        esac
        authority=${url#https://}
        authority=${authority%%/*}
        authority=${authority##*@}
        authority=$(printf '%s' "$authority" | /usr/bin/tr '[:upper:]' '[:lower:]')
        i=0
        while host=$(/usr/bin/printenv "\(hostVariable)$i"); do
          if [ "$host" = "$authority" ]; then
            /usr/bin/printenv "MEATPROXYIDE_ASKPASS_${field}_$i"
            exit $?
          fi
          i=$((i + 1))
        done
        exit 1

        """

    /// Каталог со скриптом и переменные окружения для процесса git.
    let directory: URL
    let environment: [String: String]

    /// Ключ хоста, как его пишет git в запросе: `host` или `host:port` (нижний регистр).
    /// `nil` — адрес не https.
    static func hostKey(forRemoteURL remoteURL: String) -> String? {
        guard let location = RemoteURLParser.parse(remoteURL), location.transport == .https else { return nil }
        return location.port.map { "\(location.host):\($0)" } ?? location.host
    }

    /// Учётные данные для https-адресов `remoteURLs` (по одному на хост, первый найденный).
    /// Нет ни одного — `nil`: команда запускается как обычно.
    static func prepare(
        remoteURLs: [String], provider: any RemoteCredentialProviding
    ) async throws -> GitAskPass? {
        var credentials: [(host: String, credential: RemoteCredential)] = []
        var seen: Set<String> = []
        for url in remoteURLs {
            guard let host = hostKey(forRemoteURL: url), !seen.contains(host) else { continue }
            seen.insert(host)
            try Task.checkCancellation()
            if let credential = await provider.credential(forRemoteURL: url) {
                credentials.append((host, credential))
            }
        }
        guard !credentials.isEmpty else { return nil }
        return try make(credentials)
    }

    static func make(_ credentials: [(host: String, credential: RemoteCredential)]) throws -> GitAskPass {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("meatproxyide-askpass-\(UUID().uuidString)")
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("askpass.sh")
        do {
            guard
                manager.createFile(
                    atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700])
            else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
        var environment = ["GIT_ASKPASS": file.path]
        for (index, entry) in credentials.enumerated() {
            environment["\(hostVariable)\(index)"] = entry.host
            environment["\(usernameVariable)\(index)"] = entry.credential.username
            environment["\(passwordVariable)\(index)"] = entry.credential.password
        }
        return GitAskPass(directory: directory, environment: environment)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
