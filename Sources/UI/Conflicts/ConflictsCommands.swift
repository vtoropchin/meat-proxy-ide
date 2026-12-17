import Core
import Observation

extension CommandID {
    public static let conflictsResolve: CommandID = "conflictsResolve"
}

extension Command {
    /// Git ▸ Resolve Conflicts…: открыть панель конфликтов, пока идёт merge, rebase,
    /// cherry-pick или revert.
    public static var conflictsResolve: Command {
        .projectWindow(
            .conflictsResolve, String(localized: "Resolve Conflicts…", table: "UIGit", comment: "Git menu item"), MenuPlacement(.git, group: 2, order: 100),
            isEnabled: { window in
                (window.context.repository?.operation ?? .none) != .none && window.context.layout.zone(of: .conflicts) != nil
            },
            perform: { $0.showPanel(.conflicts) })
    }
}

/// Открывает панель конфликтов, когда операция останавливается на конфликтах (как
/// диалог Conflicts в JetBrains): при переходе «конфликтов нет» → «есть», в том числе при
/// открытии проекта посреди конфликта. Панель не зарегистрирована — ничего не делает.
@MainActor
final class ConflictsAutoShow {
    private let repository: Repository
    private let layout: ProjectLayout
    private var wasStopped = false

    init(repository: Repository, layout: ProjectLayout) {
        self.repository = repository
        self.layout = layout
        track()
    }

    private func track() {
        let stopped = withObservationTracking {
            ConflictsModel.isStopped(on: repository)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        if stopped, !wasStopped, layout.zone(of: .conflicts) != nil {
            layout.showPanel(.conflicts)
        }
        wasStopped = stopped
    }
}
