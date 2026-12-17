import Core
import SwiftUI
import Testing
@testable import UI

/// Обработчик стрелок поля поиска попапа веток — без показа попапа.
@Suite struct BranchSearchArrowTests {
    private let feat = "folder:local:feat"

    private func rows(expanded: Bool = false) -> [BranchTreeRow] {
        let refs = ["main", "feat/one", "feat/two"].map {
            Ref(fullName: "refs/heads/\($0)", kind: .localBranch, target: ObjectID("aaa"), isHead: $0 == "main")
        }
        return BranchTreeSection.sections(refs: refs, filter: "", expansion: [feat: expanded]).flatMap(\.rows)
    }

    private func press(
        _ key: SwiftUI.KeyEquivalent, on id: String, modifiers: EventModifiers = [], searchIsEmpty: Bool = true,
        rows: [BranchTreeRow]
    ) -> (result: BranchSearchArrow, selected: String?) {
        var selection: BranchSelection? = BranchSelection(in: rows)
        selection?.select(id: id)
        let result = BranchSearchArrow.handle(
            key, modifiers: modifiers, searchIsEmpty: searchIsEmpty, rows: rows, selection: &selection)
        return (result, selection?.selectedID)
    }

    @Test func rightExpandsFolder() {
        let outcome = press(.rightArrow, on: feat, rows: rows())
        #expect(outcome.result == .handled(BranchFolderChange(id: feat, expanded: true)))
        #expect(outcome.selected == feat)
    }

    @Test func leftCollapsesFolder() {
        let outcome = press(.leftArrow, on: feat, rows: rows(expanded: true))
        #expect(outcome.result == .handled(BranchFolderChange(id: feat, expanded: false)))
    }

    @Test func leftOnBranchSelectsFolder() {
        #expect(press(.leftArrow, on: "refs/heads/feat/two", rows: rows(expanded: true)).selected == feat)
    }

    @Test func verticalArrowsMoveSelection() {
        #expect(press(.downArrow, on: "refs/heads/main", rows: rows()).selected == feat)
        #expect(press(.upArrow, on: feat, rows: rows()).selected == "refs/heads/main")
    }

    /// Стрелки macOS приходят с флагами `numericPad` и `function` (raw 64).
    @Test func systemArrowFlagsAreNotModifiers() {
        let flags: EventModifiers = [.numericPad, EventModifiers(rawValue: 64)]
        #expect(press(.downArrow, on: "refs/heads/main", modifiers: flags, rows: rows()).selected == feat)
        #expect(press(.upArrow, on: feat, modifiers: flags, rows: rows()).selected == "refs/heads/main")
        #expect(press(.leftArrow, on: "refs/heads/feat/two", modifiers: flags, rows: rows(expanded: true)).selected == feat)
        #expect(
            press(.rightArrow, on: feat, modifiers: flags, rows: rows()).result
                == .handled(BranchFolderChange(id: feat, expanded: true)))
    }

    @Test(arguments: [SwiftUI.KeyEquivalent.leftArrow, .rightArrow])
    func horizontalArrowsStayInNonEmptySearchField(key: SwiftUI.KeyEquivalent) {
        let outcome = press(key, on: feat, searchIsEmpty: false, rows: rows())
        #expect(outcome.result == .ignored)
        #expect(outcome.selected == feat)
    }

    @Test func verticalArrowsWorkWithNonEmptySearchField() {
        #expect(press(.downArrow, on: "refs/heads/main", searchIsEmpty: false, rows: rows()).selected == feat)
    }

    @Test(arguments: [EventModifiers.option, .shift, .command, .control])
    func modifiedArrowsStayInSearchField(modifiers: EventModifiers) {
        for key: SwiftUI.KeyEquivalent in [.upArrow, .downArrow, .leftArrow, .rightArrow] {
            let outcome = press(key, on: feat, modifiers: modifiers, rows: rows())
            #expect(outcome.result == .ignored)
            #expect(outcome.selected == feat)
        }
    }
}
