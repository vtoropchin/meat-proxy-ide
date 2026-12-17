import Foundation

/// Проверка имени новой ветки до вызова git (правила `git check-ref-format --branch`, упрощённо),
/// чтобы диалог показывал причину сразу, а не ошибку git после нажатия.
public enum BranchName {
    /// Причина, по которой имя не подходит; `nil` — имя допустимо.
    /// `existing` — занятые имена локальных веток.
    public static func problem(with name: String, existing: [String] = []) -> String? {
        if name.isEmpty || name.allSatisfy(\.isWhitespace) { return String(localized: "Branch name is empty", table: "Core", comment: "Branch name validation") }
        if name == "HEAD" { return String(localized: "'HEAD' is not a valid branch name", table: "Core", comment: "Branch name validation") }
        let lowered = name.lowercased()
        // Ссылки — файлы в .git/refs: регистр на macOS не различается, `a` и `a/b` не уживаются.
        if let taken = existing.first(where: { $0.lowercased() == lowered }) {
            return String(localized: "Branch '\(taken)' already exists", table: "Core", comment: "Branch name validation; %@ is the existing branch")
        }
        if let clash = existing.first(where: { lowered.hasPrefix($0.lowercased() + "/") || $0.lowercased().hasPrefix(lowered + "/") }) {
            return String(localized: "Conflicts with existing branch '\(clash)'", table: "Core", comment: "Branch name validation; %@ is the existing branch")
        }
        let forbidden: Set<Character> = [" ", "~", "^", ":", "?", "*", "[", "\\", "\t", "\n"]
        if let bad = name.first(where: { forbidden.contains($0) || $0.asciiValue.map { $0 < 0x20 || $0 == 0x7F } == true }) {
            return bad == " "
                ? String(localized: "Branch name cannot contain spaces", table: "Core", comment: "Branch name validation")
                : String(localized: "Branch name cannot contain '\(String(bad))'", table: "Core", comment: "Branch name validation; %@ is the forbidden character")
        }
        if name == "@" || name.contains("@{") { return String(localized: "Branch name cannot contain '@{'", table: "Core", comment: "Branch name validation") }
        if name.contains("..") { return String(localized: "Branch name cannot contain '..'", table: "Core", comment: "Branch name validation") }
        if name.hasPrefix("-") { return String(localized: "Branch name cannot start with '-'", table: "Core", comment: "Branch name validation") }
        if name.hasSuffix(".") || name.hasSuffix(".lock") { return String(localized: "Branch name cannot end with '.' or '.lock'", table: "Core", comment: "Branch name validation") }
        if name.hasPrefix("/") || name.hasSuffix("/") || name.contains("//") {
            return String(localized: "Branch name cannot start or end with '/' or contain '//'", table: "Core", comment: "Branch name validation")
        }
        if name.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".lock") }) {
            return String(localized: "Name parts cannot start with '.' or end with '.lock'", table: "Core", comment: "Branch name validation")
        }
        return nil
    }
}
