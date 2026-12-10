/// Проверка имени новой ветки до вызова git (правила `git check-ref-format --branch`, упрощённо),
/// чтобы диалог показывал причину сразу, а не ошибку git после нажатия.
public enum BranchName {
    /// Причина, по которой имя не подходит; `nil` — имя допустимо.
    /// `existing` — занятые имена локальных веток.
    public static func problem(with name: String, existing: [String] = []) -> String? {
        if name.isEmpty || name.allSatisfy(\.isWhitespace) { return "Branch name is empty" }
        if name == "HEAD" { return "'HEAD' is not a valid branch name" }
        let lowered = name.lowercased()
        // Ссылки — файлы в .git/refs: регистр на macOS не различается, `a` и `a/b` не уживаются.
        if let taken = existing.first(where: { $0.lowercased() == lowered }) {
            return "Branch '\(taken)' already exists"
        }
        if let clash = existing.first(where: { lowered.hasPrefix($0.lowercased() + "/") || $0.lowercased().hasPrefix(lowered + "/") }) {
            return "Conflicts with existing branch '\(clash)'"
        }
        let forbidden: Set<Character> = [" ", "~", "^", ":", "?", "*", "[", "\\", "\t", "\n"]
        if let bad = name.first(where: { forbidden.contains($0) || $0.asciiValue.map { $0 < 0x20 || $0 == 0x7F } == true }) {
            return bad == " " ? "Branch name cannot contain spaces" : "Branch name cannot contain '\(bad)'"
        }
        if name == "@" || name.contains("@{") { return "Branch name cannot contain '@{'" }
        if name.contains("..") { return "Branch name cannot contain '..'" }
        if name.hasPrefix("-") { return "Branch name cannot start with '-'" }
        if name.hasSuffix(".") || name.hasSuffix(".lock") { return "Branch name cannot end with '.' or '.lock'" }
        if name.hasPrefix("/") || name.hasSuffix("/") || name.contains("//") {
            return "Branch name cannot start or end with '/' or contain '//'"
        }
        if name.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".lock") }) {
            return "Name parts cannot start with '.' or end with '.lock'"
        }
        return nil
    }
}
