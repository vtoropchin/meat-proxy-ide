/// Параметры коммита. Коммитится текущий индекс.
public struct CommitOptions: Equatable, Sendable {
    public var amend: Bool
    public var signOff: Bool
    public var allowEmpty: Bool
    /// Пропустить хуки pre-commit и commit-msg (`--no-verify`). По умолчанию хуки работают.
    public var skipHooks: Bool

    public init(amend: Bool = false, signOff: Bool = false, allowEmpty: Bool = false, skipHooks: Bool = false) {
        self.amend = amend
        self.signOff = signOff
        self.allowEmpty = allowEmpty
        self.skipHooks = skipHooks
    }
}

public struct FetchOptions: Equatable, Sendable {
    /// Remote; `nil` — все remote (`--all`).
    public var remote: String?
    public var prune: Bool
    /// Что получить (`refs/pull/7/head`); пусто — refspec из настроек remote. Только вместе
    /// с `remote`. Без `:<dst>` новые ссылки не создаются, объекты — в FETCH_HEAD; git при этом
    /// обновляет remote-ветки, подходящие под refspec remote из настроек (`origin/main`).
    public var refspecs: [String]

    public init(remote: String? = nil, prune: Bool = true, refspecs: [String] = []) {
        self.remote = remote
        self.prune = prune
        self.refspecs = refspecs
    }
}

public struct PullOptions: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Как настроено у пользователя (`pull.rebase` и т.п.).
        case configured
        case merge
        case rebase
        case fastForwardOnly
    }

    public var mode: Mode
    /// Remote и ветка; `nil` — upstream текущей ветки. Ветка без remote — ошибка.
    public var remote: String?
    public var branch: String?

    public init(mode: Mode = .configured, remote: String? = nil, branch: String? = nil) {
        self.mode = mode
        self.remote = remote
        self.branch = branch
    }
}

public struct PushOptions: Equatable, Sendable {
    /// Remote; `nil` — по настройкам git (upstream текущей ветки).
    public var remote: String?
    /// Refspec (`main`, `HEAD:refs/heads/feature`); `nil` — по настройкам git. Только вместе с `remote`.
    public var refspec: String?
    /// Задать upstream (`--set-upstream`).
    public var setUpstream: Bool
    /// `--force-with-lease`; безусловный `--force` не поддерживается.
    public var forceWithLease: Bool
    /// Все теги (`--tags`).
    public var tags: Bool
    /// Аннотированные теги, указывающие на отправляемые коммиты (`--follow-tags`).
    public var followTags: Bool

    public init(
        remote: String? = nil, refspec: String? = nil, setUpstream: Bool = false,
        forceWithLease: Bool = false, tags: Bool = false, followTags: Bool = false
    ) {
        self.remote = remote
        self.refspec = refspec
        self.setUpstream = setUpstream
        self.forceWithLease = forceWithLease
        self.tags = tags
        self.followTags = followTags
    }
}

public enum CheckoutTarget: Equatable, Sendable {
    /// Переключиться на локальную ветку (или создать её от одноимённой remote-ветки).
    case branch(String)
    /// Создать ветку от `startPoint` (`nil` — от HEAD) и переключиться.
    case newBranch(String, startPoint: String?)
    /// Detached HEAD на ревизии.
    case detached(String)
}

public struct MergeOptions: Equatable, Sendable {
    public enum FastForward: Equatable, Sendable {
        case configured
        case noFastForward
        case fastForwardOnly
    }

    public var fastForward: FastForward

    public init(fastForward: FastForward = .configured) {
        self.fastForward = fastForward
    }
}

/// Что делать с незавершённой операцией (merge, rebase).
public enum OperationControl: Equatable, Sendable {
    case `continue`
    case abort
    /// Только для rebase.
    case skip
}
