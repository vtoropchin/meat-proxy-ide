import Testing
@testable import Core

@Suite struct TreeArrowNavigationTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var direction: TreeArrowDirection
        var isDirectory: Bool
        var isExpanded: Bool
        var hasChildren: Bool
        var hasParent: Bool
        var expected: TreeArrowAction
        var testDescription: String {
            "\(direction) dir:\(isDirectory) expanded:\(isExpanded) children:\(hasChildren) parent:\(hasParent) → \(expected)"
        }
    }

    static func make(
        _ direction: TreeArrowDirection, dir: Bool, expanded: Bool = false, children: Bool = false, parent: Bool = true,
        _ expected: TreeArrowAction
    ) -> Case {
        Case(direction: direction, isDirectory: dir, isExpanded: expanded, hasChildren: children, hasParent: parent, expected: expected)
    }

    @Test(arguments: [
        // →
        make(.right, dir: true, .expand),
        make(.right, dir: true, children: true, .expand),
        make(.right, dir: true, parent: false, .expand),
        make(.right, dir: true, expanded: true, children: true, .selectFirstChild),
        make(.right, dir: true, expanded: true, children: true, parent: false, .selectFirstChild),
        // пустой или ещё не загруженный раскрытый каталог
        make(.right, dir: true, expanded: true, .nothing),
        make(.right, dir: false, .selectNext),
        make(.right, dir: false, parent: false, .selectNext),
        // ←
        make(.left, dir: true, expanded: true, children: true, .collapse),
        make(.left, dir: true, expanded: true, .collapse),
        make(.left, dir: true, expanded: true, children: true, parent: false, .collapse),
        make(.left, dir: true, children: true, .selectParent),
        make(.left, dir: false, .selectParent),
        make(.left, dir: true, parent: false, .nothing),
        make(.left, dir: false, parent: false, .nothing),
    ])
    func action(_ c: Case) {
        #expect(TreeArrowNavigation.action(
            for: c.direction, isDirectory: c.isDirectory, isExpanded: c.isExpanded,
            hasChildren: c.hasChildren, hasParent: c.hasParent) == c.expected)
    }
}
