/// Какие коммиты уйдут при push: правила выбора ревизий для `git log` (чистые функции).
public enum PushCommitRange {
    /// Предел списка коммитов окна Push.
    public static let limit = 1000

    /// Ревизии исходящих коммитов.
    ///
    /// - Ветка с upstream, и цель — тот же upstream: `<upstream>..HEAD`.
    /// - Иначе — HEAD без всего, что достижимо из веток выбранного remote (`^refs/remotes/<remote>/…`).
    ///
    /// `upstream` — имя вида `origin/main`; upstream, чьей ветки на remote уже нет, не считается.
    public static func outgoingRevisions(
        upstream: String?, remote: String, target: String, remoteRefs refs: [Ref]
    ) -> [String] {
        if let upstream, upstream == "\(remote)/\(target)",
            refs.contains(where: { $0.fullName == "refs/remotes/\(upstream)" })
        {
            return ["\(upstream)..HEAD"]
        }
        let prefix = "refs/remotes/\(remote)/"
        let excluded = refs.filter { $0.kind == .remoteBranch && $0.fullName.hasPrefix(prefix) }
            .map { "^\($0.fullName)" }
        return ["HEAD"] + excluded
    }

    /// Коммиты целевой ветки на remote, которых нет в HEAD; `nil` — цели на remote нет.
    public static func incomingRevisions(remote: String, target: String, refs: [Ref]) -> [String]? {
        let name = "refs/remotes/\(remote)/\(target)"
        return refs.contains { $0.fullName == name } ? ["HEAD..\(name)"] : nil
    }

    /// Ветка цели на remote по умолчанию: ветка upstream, если он на выбранном remote, иначе имя локальной ветки.
    public static func defaultTarget(branch: String, upstream: String?, remote: String) -> String {
        guard let upstream, upstream.hasPrefix(remote + "/") else { return branch }
        return String(upstream.dropFirst(remote.count + 1))
    }

    /// Remote по умолчанию: remote upstream, иначе `origin`, иначе первый.
    public static func defaultRemote(upstream: String?, remotes: [Remote]) -> String? {
        if let upstream, let owner = remotes.map(\.name).filter({ upstream.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
            return owner
        }
        return remotes.first(where: { $0.name == "origin" })?.name ?? remotes.first?.name
    }
}
