import Foundation

/// Строка оболочки, которая запускает агента с промптом из файла.
///
/// Промпт не вводится в терминал целиком: только что запущенная оболочка ещё в каноническом
/// режиме pty, а там строка ввода ограничена ~1 КБ — длинный промпт обрезался бы вместе с
/// закрывающей кавычкой и Enter. Короткая строка `agent "$(cat '<файл>')"` помещается всегда
/// и работает в zsh, bash и fish (3.4+).
enum AgentShellCommand {
    /// `agent` — команда пользователя как есть (может содержать флаги), путь — в одинарных кавычках.
    static func line(agent: String, promptFile: URL) -> String {
        "\(agent) \"$(cat \(singleQuoted(promptFile.path)))\""
    }

    /// Записать промпт во временный файл (`$TMPDIR/meatproxyide-agent-prompts/<uuid>.md`);
    /// файлы чистит система вместе с временным каталогом.
    static func writePrompt(_ prompt: String, directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = directory.appendingPathComponent("meatproxyide-agent-prompts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(UUID().uuidString).md")
        try prompt.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    static func singleQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
