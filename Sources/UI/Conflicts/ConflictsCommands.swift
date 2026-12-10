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
            .conflictsResolve, "Resolve Conflicts…", MenuPlacement(.git, group: 2, order: 100),
            isEnabled: { window in
                window.context.repository.operation != .none && window.context.layout.zone(of: .conflicts) != nil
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

    static func isStopped(on repository: Repository) -> Bool {
        repository.operation != .none && !(repository.status?.conflicted.isEmpty ?? true)
    }

    private func track() {
        let stopped = withObservationTracking {
            Self.isStopped(on: repository)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        if stopped, !wasStopped, layout.zone(of: .conflicts) != nil {
            layout.showPanel(.conflicts)
        }
        wasStopped = stopped
    }
}
