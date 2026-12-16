/// Стрелка без модификаторов в дереве файлов.
public enum TreeArrowDirection: Sendable {
    case left, right
}

/// Что делает стрелка с выделенной строкой дерева.
public enum TreeArrowAction: Equatable, Sendable {
    case expand, collapse, selectFirstChild, selectParent, nothing
}

/// ← / → в деревьях файлов (как в JetBrains): → раскрывает каталог, следующее → выделяет первого
/// ребёнка; ← сворачивает раскрытый каталог, иначе выделяет родителя.
public enum TreeArrowNavigation {
    /// `hasChildren` — показанные дети: у ещё не загруженного каталога их нет.
    public static func action(
        for direction: TreeArrowDirection, isDirectory: Bool, isExpanded: Bool, hasChildren: Bool, hasParent: Bool
    ) -> TreeArrowAction {
        switch direction {
        case .right:
            guard isDirectory else { return .nothing }
            guard isExpanded else { return .expand }
            return hasChildren ? .selectFirstChild : .nothing
        case .left:
            if isDirectory && isExpanded { return .collapse }
            return hasParent ? .selectParent : .nothing
        }
    }
}
