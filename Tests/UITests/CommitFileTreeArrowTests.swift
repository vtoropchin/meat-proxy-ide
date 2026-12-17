import Core
import SwiftUI
import Testing
@testable import UI

/// ←/→ в дереве файлов коммита (Git log): какие нажатия идут в `TreeArrowNavigation`.
@MainActor struct CommitFileTreeArrowTests {
    /// Стрелки macOS приходят с флагами `numericPad` и `function` (raw 64).
    @Test func systemArrowFlagsAreNotModifiers() {
        let flags: EventModifiers = [.numericPad, EventModifiers(rawValue: 64), .capsLock]
        #expect(CommitDetailsView.treeArrow(SwiftUI.KeyEquivalent.leftArrow, modifiers: flags) == .left)
        #expect(CommitDetailsView.treeArrow(SwiftUI.KeyEquivalent.rightArrow, modifiers: flags) == .right)
        #expect(CommitDetailsView.treeArrow(SwiftUI.KeyEquivalent.rightArrow, modifiers: []) == .right)
    }

    @Test(arguments: [EventModifiers.option, .shift, .command, .control])
    func modifiedArrowsAreIgnored(_ modifier: EventModifiers) {
        let flags: EventModifiers = [.numericPad, EventModifiers(rawValue: 64), modifier]
        #expect(CommitDetailsView.treeArrow(SwiftUI.KeyEquivalent.leftArrow, modifiers: flags) == nil)
        #expect(CommitDetailsView.treeArrow(SwiftUI.KeyEquivalent.rightArrow, modifiers: flags) == nil)
    }

    @Test func otherKeysAreIgnored() {
        #expect(CommitDetailsView.treeArrow(SwiftUI.KeyEquivalent.upArrow, modifiers: []) == nil)
    }
}
