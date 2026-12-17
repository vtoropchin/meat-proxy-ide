import Foundation

/// Конфликтный файл в панели конфликтов.
public struct ConflictFile: Equatable, Sendable, Identifiable {
    public var path: RepoPath
    public var kind: ConflictKind
    /// «Both modified», «Deleted by them» — глазами пользователя для текущей операции.
    public var description: String

    public init(path: RepoPath, kind: ConflictKind, description: String) {
        self.path = path
        self.kind = kind
        self.description = description
    }

    public var id: RepoPath { path }
}

/// Готовый промпт для агента («Попросить агента»): операция, файлы, стороны и что делать.
/// Агент только разрешает файлы; продолжает или прерывает операцию пользователь в панели.
public enum ConflictAgentPrompt {
    public static func make(
        repositoryPath: String, details: InProgressOperationDetails, currentBranch: String?, files: [ConflictFile]
    ) -> String {
        var lines: [String] = []
        lines.append("Resolve the Git \(operationName(details.operation)) conflicts in the repository at \(repositoryPath).")
        lines.append("")
        lines.append(ConflictsSummary.englishHeadline(details: details, currentBranch: currentBranch) + ".")
        if details.operation == .rebase, let applying = details.applying {
            lines.append("Stopped while applying \(describe(applying)).")
        }
        if details.operation == .rebase {
            lines.append(
                "In this rebase, \"yours\" is the commit being replayed (git \"theirs\", stage 3) and "
                    + "\"theirs\" is the branch being rebased onto (git \"ours\", stage 2).")
        }
        lines.append("")
        lines.append("Conflicted files:")
        for file in files {
            lines.append("- \(file.path.rawValue) (\(ConflictRules.englishDescription(of: file.kind, during: details.operation).lowercased()))")
        }
        lines.append("")
        lines.append(
            "For each file, combine the intent of both sides and remove all conflict markers. Stage each "
                + "resolved file with `git add` (or `git rm` when the right result is a deletion). Build or test "
                + "if the project allows it.")
        lines.append(
            "Do not run `git \(controlCommand(details.operation)) --continue`, `--abort` or `--skip`, and do not "
                + "commit: I will review the result and continue the operation myself.")
        return lines.joined(separator: "\n")
    }

    static func operationName(_ operation: InProgressOperation) -> String {
        switch operation {
        case .none: "merge"
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        }
    }

    static func controlCommand(_ operation: InProgressOperation) -> String {
        operationName(operation)
    }

    static func describe(_ commit: CommitSummary) -> String {
        commit.subject.isEmpty ? commit.id.short() : "\(commit.id.short()) \"\(commit.subject)\""
    }
}

/// Заголовок панели конфликтов: что за операция и над чем.
public enum ConflictsSummary {
    /// «Rebasing feature onto 1a2b3c4d "main change"», «Merging 1a2b3c4d "…" into main».
    public static func headline(details: InProgressOperationDetails, currentBranch: String?) -> String {
        let target = details.target.map(ConflictAgentPrompt.describe)
        let applying = details.applying.map(ConflictAgentPrompt.describe)
        switch details.operation {
        case .none:
            return String(localized: "No merge or rebase in progress", table: "Core", comment: "Conflicts panel headline")
        case .merge:
            switch (target, currentBranch) {
            case let (target?, branch?):
                return String(localized: "Merging \(target) into \(branch)", table: "Core", comment: "Conflicts panel headline; merged commit, then the current branch")
            case let (target?, nil):
                return String(localized: "Merging \(target)", table: "Core", comment: "Conflicts panel headline; %@ is the merged commit")
            case let (nil, branch?):
                return String(localized: "Merging changes into \(branch)", table: "Core", comment: "Conflicts panel headline; %@ is the current branch")
            case (nil, nil):
                return String(localized: "Merging changes", table: "Core", comment: "Conflicts panel headline")
            }
        case .rebase:
            let branch = details.rebasingBranch ?? "detached HEAD"
            guard let target else {
                return String(localized: "Rebasing \(branch)", table: "Core", comment: "Conflicts panel headline; %@ is the rebased branch")
            }
            return String(localized: "Rebasing \(branch) onto \(target)", table: "Core", comment: "Conflicts panel headline; rebased branch, then the new base")
        case .cherryPick:
            switch (applying, currentBranch) {
            case let (commit?, branch?):
                return String(localized: "Cherry-picking \(commit) onto \(branch)", table: "Core", comment: "Conflicts panel headline; commit, then the current branch")
            case let (commit?, nil):
                return String(localized: "Cherry-picking \(commit)", table: "Core", comment: "Conflicts panel headline; %@ is the commit")
            case let (nil, branch?):
                return String(localized: "Cherry-picking a commit onto \(branch)", table: "Core", comment: "Conflicts panel headline; %@ is the current branch")
            case (nil, nil):
                return String(localized: "Cherry-picking a commit", table: "Core", comment: "Conflicts panel headline")
            }
        case .revert:
            switch (applying, currentBranch) {
            case let (commit?, branch?):
                return String(localized: "Reverting \(commit) on \(branch)", table: "Core", comment: "Conflicts panel headline; commit, then the current branch")
            case let (commit?, nil):
                return String(localized: "Reverting \(commit)", table: "Core", comment: "Conflicts panel headline; %@ is the commit")
            case let (nil, branch?):
                return String(localized: "Reverting a commit on \(branch)", table: "Core", comment: "Conflicts panel headline; %@ is the current branch")
            case (nil, nil):
                return String(localized: "Reverting a commit", table: "Core", comment: "Conflicts panel headline")
            }
        }
    }

    /// Тот же заголовок по-английски, независимо от языка интерфейса: для промпта агенту.
    static func englishHeadline(details: InProgressOperationDetails, currentBranch: String?) -> String {
        let target = details.target.map(ConflictAgentPrompt.describe)
        switch details.operation {
        case .none:
            return "No merge or rebase in progress"
        case .merge:
            let into = currentBranch.map { " into \($0)" } ?? ""
            return "Merging \(target ?? "changes")\(into)"
        case .rebase:
            let branch = details.rebasingBranch ?? "detached HEAD"
            return "Rebasing \(branch)" + (target.map { " onto \($0)" } ?? "")
        case .cherryPick:
            return "Cherry-picking \(details.applying.map(ConflictAgentPrompt.describe) ?? "a commit")"
                + (currentBranch.map { " onto \($0)" } ?? "")
        case .revert:
            return "Reverting \(details.applying.map(ConflictAgentPrompt.describe) ?? "a commit")"
                + (currentBranch.map { " on \($0)" } ?? "")
        }
    }
}
