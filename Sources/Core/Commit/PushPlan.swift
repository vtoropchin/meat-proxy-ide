/// Куда отправлять коммит после Commit and Push.
///
/// - у ветки есть upstream — обычный push (настройки git пользователя);
/// - upstream нет — в `origin` (или в единственный remote) с `--set-upstream` под тем же именем;
/// - detached HEAD и репозиторий без remote — отказ с понятной причиной.
public enum PushPlan {
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case detachedHead
        case noRemote
        /// Несколько remote, и ни один не `origin`: какой выбрать, решает пользователь.
        case ambiguousRemote([String])

        public var description: String {
            switch self {
            case .detachedHead: "Cannot push: HEAD is detached"
            case .noRemote: "Cannot push: the repository has no remotes"
            case .ambiguousRemote(let names): "Cannot push: no upstream, choose a remote (\(names.joined(separator: ", ")))"
            }
        }
    }

    public static func options(for branch: BranchStatus, remotes: [Remote]) throws(Failure) -> PushOptions {
        guard let name = branch.name else { throw .detachedHead }
        if branch.upstream != nil { return PushOptions() }
        let remote: String
        if remotes.contains(where: { $0.name == "origin" }) {
            remote = "origin"
        } else if remotes.count == 1 {
            remote = remotes[0].name
        } else if remotes.isEmpty {
            throw .noRemote
        } else {
            throw .ambiguousRemote(remotes.map(\.name))
        }
        return PushOptions(remote: remote, refspec: name, setUpstream: true)
    }
}
