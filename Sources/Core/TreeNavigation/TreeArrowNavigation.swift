/// Стрелка без модификаторов в дереве файлов.
public enum TreeArrowDirection: Sendable {
    case left, right
}

/// Что делает стрелка с выделенной строкой дерева.
public enum TreeArrowAction: Equatable, Sendable {
    case expand, collapse, selectFirstChild, selectParent
    /// Следующая видимая строка, как ↓ (у последней строки — ничего).
    case selectNext
    case nothing
}

/// ← / → в деревьях файлов (как в JetBrains): → раскрывает каталог, следующее → выделяет первого
/// ребёнка, → на файле и на раскрытом пустом каталоге идёт на следующую видимую строку (глубже или
/// выше по дереву — как ↓); раскрытый каталог, чьи дети ещё читаются, → не покидает;
/// ← сворачивает раскрытый каталог, иначе выделяет родителя.
public enum TreeArrowNavigation {
    /// `hasChildren` — показанные дети; `isLoading` — дети каталога ещё читаются (их пока нет).
    public static func action(
        for direction: TreeArrowDirection, isDirectory: Bool, isExpanded: Bool, hasChildren: Bool, hasParent: Bool,
        isLoading: Bool = false
    ) -> TreeArrowAction {
        switch direction {
        case .right:
            guard isDirectory else { return .selectNext }
            guard isExpanded else { return .expand }
            if hasChildren { return .selectFirstChild }
            return isLoading ? .nothing : .selectNext
        case .left:
            if isDirectory && isExpanded { return .collapse }
            return hasParent ? .selectParent : .nothing
        }
    }
}
