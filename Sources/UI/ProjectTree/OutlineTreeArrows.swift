import AppKit
import Core

extension NSOutlineView {
    /// ← / → по `TreeArrowNavigation` для деревьев файлов. `false` — клавиша не наша (не стрелка,
    /// модификаторы, выделена не одна строка): её обрабатывает `NSOutlineView`. `isLoading` — дети
    /// элемента ещё читаются: → на нём ждёт, а не уходит на следующую строку.
    func handleTreeArrow(_ event: NSEvent, isLoading: (Any) -> Bool = { _ in false }) -> Bool {
        let direction: TreeArrowDirection
        switch event.keyCode {
        case 123: direction = .left
        case 124: direction = .right
        default: return false
        }
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard modifiers.isEmpty, selectedRowIndexes.count == 1, let item = item(atRow: selectedRow) else { return false }
        let parent = parent(forItem: item)
        let children = numberOfChildren(ofItem: item)
        switch TreeArrowNavigation.action(
            for: direction, isDirectory: isExpandable(item), isExpanded: isItemExpanded(item),
            hasChildren: children > 0, hasParent: parent != nil,
            isLoading: isLoading(item))
        {
        case .expand: expandItem(item)
        case .collapse: collapseItem(item)
        case .selectFirstChild: selectTreeItem(child(0, ofItem: item))
        case .selectParent: selectTreeItem(parent)
        case .selectNext: if selectedRow + 1 < numberOfRows { selectTreeItem(self.item(atRow: selectedRow + 1)) }
        case .nothing: break
        }
        return true
    }

    private func selectTreeItem(_ item: Any?) {
        guard let item else { return }
        let row = row(forItem: item)
        guard row >= 0 else { return }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        scrollRowToVisible(row)
    }
}
