/// Ветка в попапе веток: локальная или remote.
public struct BranchEntry: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case local
        /// Remote-ветка; `remote` — имя remote (`origin`).
        case remote(String)
    }

    public var ref: Ref
    public var kind: Kind

    public init(ref: Ref, kind: Kind) {
        self.ref = ref
        self.kind = kind
    }

    public var id: String { ref.fullName }
    /// Имя для показа и для команд git: `main`, `origin/main`.
    public var name: String { ref.shortName }
    public var isCurrent: Bool { ref.isHead }
    public var isRemote: Bool { kind != .local }

    /// Имя локальной ветки: у remote-ветки — без имени remote (`origin/feature` → `feature`).
    public var localName: String {
        guard case .remote(let remote) = kind else { return name }
        return String(name.dropFirst(remote.count + 1))
    }

    /// «↑2 ↓1» относительно upstream; `nil` — upstream не задан или ветка синхронна.
    public var syncText: String? {
        guard kind == .local, ref.upstream != nil, !ref.upstreamGone else { return nil }
        var parts: [String] = []
        if let ahead = ref.ahead, ahead > 0 { parts.append("↑\(ahead)") }
        if let behind = ref.behind, behind > 0 { parts.append("↓\(behind)") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Ветки репозитория для попапа: локальные (текущая первой, остальные по имени) и remote
/// (по имени, без символических `origin/HEAD`), с фильтром по подстроке без учёта регистра.
public struct BranchList: Equatable, Sendable {
    public var local: [BranchEntry]
    public var remote: [BranchEntry]

    public init(refs: [Ref], filter: String = "") {
        let needle = Self.needle(filter)
        func matches(_ entry: BranchEntry) -> Bool {
            needle.isEmpty || entry.name.lowercased().contains(needle)
        }
        local = refs.filter { $0.kind == .localBranch }
            .map { BranchEntry(ref: $0, kind: .local) }
            .filter(matches)
            .sorted { lhs, rhs in
                lhs.isCurrent != rhs.isCurrent ? lhs.isCurrent : lhs.name.branchOrderLess(rhs.name)
            }
        remote = refs.filter { $0.kind == .remoteBranch && !$0.fullName.hasSuffix("/HEAD") }
            .compactMap { ref -> BranchEntry? in
                let short = ref.shortName
                guard let slash = short.firstIndex(of: "/") else { return nil }
                return BranchEntry(ref: ref, kind: .remote(String(short[..<slash])))
            }
            .filter(matches)
            .sorted { $0.name.branchOrderLess($1.name) }
    }

    /// Искомая подстрока фильтра: без пробелов по краям, в нижнем регистре; пустая — фильтра нет.
    static func needle(_ filter: String) -> String {
        String(filter.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()).lowercased()
    }

    public var isEmpty: Bool { local.isEmpty && remote.isEmpty }

    /// Локальная ветка с именем `name`.
    public func localBranch(named name: String) -> BranchEntry? {
        local.first { $0.name == name }
    }
}

extension String {
    /// Порядок имён веток: без учёта регистра, при равенстве — с учётом.
    func branchOrderLess(_ other: String) -> Bool {
        let lhs = lowercased(), rhs = other.lowercased()
        return lhs == rhs ? self < other : lhs < rhs
    }
}
