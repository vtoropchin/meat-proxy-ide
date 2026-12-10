/// Автор или коммитер.
public struct Signature: Equatable, Sendable {
    public var name: String
    public var email: String
    /// Секунды Unix.
    public var timestamp: Int64

    public init(name: String, email: String, timestamp: Int64) {
        self.name = name
        self.email = email
        self.timestamp = timestamp
    }
}

/// Коммит с родителями (для графа лога).
public struct Commit: Equatable, Sendable, Identifiable {
    public var id: ObjectID
    public var parents: [ObjectID]
    public var author: Signature
    public var committer: Signature
    /// Заголовок в смысле git (`%s`): первый абзац, строки склеены пробелом.
    public var subject: String
    public var body: String
    /// Первый абзац сообщения с исходными переводами строк — только если в нём больше одной
    /// строки; иначе `nil` (совпадает с `subject`, лишняя копия не хранится).
    public var subjectParagraph: String?

    public init(
        id: ObjectID, parents: [ObjectID], author: Signature, committer: Signature,
        subject: String, body: String = "", subjectParagraph: String? = nil
    ) {
        self.id = id
        self.parents = parents
        self.author = author
        self.committer = committer
        self.subject = subject
        self.body = body
        self.subjectParagraph = subjectParagraph
    }

    public var isMerge: Bool { parents.count > 1 }
}

/// Запрос к истории.
public struct LogQuery: Equatable, Sendable {
    public enum Revisions: Equatable, Sendable {
        /// От HEAD.
        case head
        /// Все ветки, теги и remote-ветки.
        case all
        /// Явный список ревизий (`main`, `origin/main..HEAD`).
        case revisions([String])
    }

    public var revisions: Revisions
    public var maxCount: Int?
    public var skip: Int
    /// Только коммиты, затрагивающие эти пути.
    public var paths: [RepoPath]
    /// Топологический порядок (детей раньше родителей) — нужен графу.
    public var topoOrder: Bool

    public init(
        revisions: Revisions = .head, maxCount: Int? = nil, skip: Int = 0,
        paths: [RepoPath] = [], topoOrder: Bool = true
    ) {
        self.revisions = revisions
        self.maxCount = maxCount
        self.skip = skip
        self.paths = paths
        self.topoOrder = topoOrder
    }
}

/// Ссылка: ветка, remote-ветка, тег.
public struct Ref: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case localBranch
        case remoteBranch
        case tag
        case other
    }

    /// Полное имя (`refs/heads/main`).
    public var fullName: String
    public var kind: Kind
    /// Объект, на который указывает ссылка.
    public var target: ObjectID
    /// Коммит, на который указывает аннотированный тег; у остальных `nil`.
    public var peeledTarget: ObjectID?
    /// Upstream локальной ветки (`refs/remotes/origin/main`).
    public var upstream: String?
    public var ahead: Int?
    public var behind: Int?
    /// Upstream задан, но ветки на remote больше нет.
    public var upstreamGone: Bool
    /// Ветка — текущая (HEAD).
    public var isHead: Bool

    public init(
        fullName: String, kind: Kind, target: ObjectID, peeledTarget: ObjectID? = nil,
        upstream: String? = nil, ahead: Int? = nil, behind: Int? = nil,
        upstreamGone: Bool = false, isHead: Bool = false
    ) {
        self.fullName = fullName
        self.kind = kind
        self.target = target
        self.peeledTarget = peeledTarget
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.upstreamGone = upstreamGone
        self.isHead = isHead
    }

    public var id: String { fullName }

    /// Коммит ссылки: у аннотированного тега — коммит, а не объект тега.
    public var commit: ObjectID { peeledTarget ?? target }

    /// Имя без `refs/heads/`, `refs/remotes/`, `refs/tags/`.
    public var shortName: String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where fullName.hasPrefix(prefix) {
            return String(fullName.dropFirst(prefix.count))
        }
        return fullName
    }
}

/// Remote с адресами (хостинг определяется по ним).
public struct Remote: Equatable, Sendable, Identifiable {
    public var name: String
    public var fetchURL: String
    public var pushURL: String

    public init(name: String, fetchURL: String, pushURL: String) {
        self.name = name
        self.fetchURL = fetchURL
        self.pushURL = pushURL
    }

    public var id: String { name }
}
