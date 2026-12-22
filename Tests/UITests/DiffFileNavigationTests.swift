import AppKit
import Core
import Foundation
import Testing
@testable import UI

/// F7 / ⇧F7 на краю диффа: подсказка, переход к соседнему файлу списка, края списка.
@MainActor
@Suite struct DiffFileNavigationTests {
    private static func diff(_ name: String, blocks: Int) -> FileDiff {
        var lines: [DiffLine] = []
        for index in 0..<blocks {
            lines.append(DiffLine(.context, "ctx\(index)"))
            lines.append(DiffLine(.removed, "old\(index)"))
            lines.append(DiffLine(.added, "new\(index)"))
        }
        return FileDiff(
            oldPath: RepoPath(name), newPath: RepoPath(name), change: .modified, oldMode: "100644", newMode: "100644",
            hunks: [DiffHunk(oldStart: 1, oldCount: blocks * 2, newStart: 1, newCount: blocks * 2, lines: lines)])
    }

    /// Список из трёх файлов: `a` (2 блока), `b` (без блоков — бинарный), `c` (3 блока).
    @MainActor private final class Files {
        let names = ["a.txt", "b.bin", "c.txt"]
        var index = 0
        var opened: [DiffStepDirection] = []
        unowned let viewer: DiffViewerView

        init(viewer: DiffViewerView) { self.viewer = viewer }

        func document(_ index: Int) -> DiffDocument {
            switch index {
            case 1: DiffDocument(diff: FileDiff(oldPath: "b.bin", newPath: "b.bin", change: .modified, isBinary: true))
            case 0: DiffDocument(diff: DiffFileNavigationTests.diff("a.txt", blocks: 2))
            default: DiffDocument(diff: DiffFileNavigationTests.diff("c.txt", blocks: 3))
            }
        }

        func neighbor(_ direction: DiffStepDirection) -> Int? {
            let target = index + (direction == .forward ? 1 : -1)
            return names.indices.contains(target) ? target : nil
        }

        var navigation: DiffFileNavigation {
            DiffFileNavigation(
                neighborName: { [self] in neighbor($0).map { names[$0] } },
                open: { [self] direction in
                    opened.append(direction)
                    guard let next = neighbor(direction) else { return }
                    index = next
                    viewer.show(document(next), selectionEnabled: false)
                })
        }
    }

    private func makeViewer() -> (NSWindow, DiffViewerView, Files) {
        let size = NSSize(width: 900, height: 400)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let viewer = DiffViewerView(frame: NSRect(origin: .zero, size: size))
        window.contentView = viewer
        viewer.layoutSubtreeIfNeeded()
        let files = Files(viewer: viewer)
        viewer.fileNavigation = files.navigation
        viewer.show(files.document(0), selectionEnabled: false)
        return (window, viewer, files)
    }

    private func press(_ viewer: DiffViewerView, shift: Bool = false) throws {
        let key = String(Character(UnicodeScalar(NSF7FunctionKey)!))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: shift ? [.shift, .function] : [.function],
            timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: 98))
        viewer.keyDown(with: event)
    }

    private func texts(in view: NSView) -> [String] {
        var result: [String] = []
        if let field = view as? NSTextField { result.append(field.stringValue) }
        for subview in view.subviews { result += texts(in: subview) }
        return result
    }

    private func buttons(of viewer: DiffViewerView) -> [NSButton] {
        func collect(_ view: NSView) -> [NSButton] {
            (view as? HoverIconButton).map { [$0] } ?? view.subviews.flatMap(collect)
        }
        return collect(viewer)
    }

    @Test func secondF7AtTheLastChangeOpensTheNextFile() throws {
        let (_, viewer, files) = makeViewer()
        try press(viewer)
        try press(viewer)
        #expect(viewer.currentChange == 1)
        try press(viewer)
        #expect(files.opened.isEmpty)
        #expect(texts(in: viewer).contains("Press F7 again to go to b.bin"))
        try press(viewer)
        #expect(files.opened == [.forward])
        #expect(viewer.document?.path == "b.bin")
        #expect(!texts(in: viewer).contains { $0.hasPrefix("Press") })
    }

    @Test func f7InFileWithoutChangesGoesStraightOn() throws {
        let (_, viewer, files) = makeViewer()
        files.index = 1
        viewer.show(files.document(1), selectionEnabled: false)
        try press(viewer)
        #expect(files.opened == [.forward])
        #expect(viewer.document?.path == "c.txt")
        // Вход — на первом изменении следующего файла.
        #expect(viewer.currentChange == 0)
    }

    @Test func shiftF7EntersThePreviousFileOnItsLastChange() throws {
        let (_, viewer, files) = makeViewer()
        files.index = 2
        viewer.show(files.document(2), selectionEnabled: false)
        try press(viewer, shift: true)
        #expect(texts(in: viewer).contains("Press ⇧F7 again to go to b.bin"))
        try press(viewer, shift: true)
        #expect(viewer.document?.path == "b.bin")
        // Из файла без блоков ⇧F7 идёт дальше сразу и входит на последнее изменение a.txt.
        try press(viewer, shift: true)
        #expect(viewer.document?.path == "a.txt")
        #expect(viewer.currentChange == 1)
    }

    @Test func otherActionsDisarm() throws {
        let (_, viewer, files) = makeViewer()
        viewer.go(toChange: 1)
        try press(viewer)
        #expect(texts(in: viewer).contains("Press F7 again to go to b.bin"))
        // Другое направление: взвод переносится, файл не открывается.
        try press(viewer, shift: true)
        #expect(viewer.currentChange == 0)
        #expect(!texts(in: viewer).contains { $0.hasPrefix("Press") })
        viewer.go(toChange: 1)
        try press(viewer)
        // Смена документа снимает взвод: нужно снова два нажатия.
        viewer.show(files.document(0), selectionEnabled: false)
        viewer.go(toChange: 1)
        try press(viewer)
        #expect(files.opened.isEmpty)
    }

    @Test func endOfTheListBeepsWithMessageAndDoesNotWrap() throws {
        let (_, viewer, files) = makeViewer()
        files.index = 2
        viewer.show(files.document(2), selectionEnabled: false)
        viewer.go(toChange: 2)
        try press(viewer)
        #expect(texts(in: viewer).contains("Last change in the last file"))
        #expect(files.opened.isEmpty)
        files.index = 0
        viewer.show(files.document(0), selectionEnabled: false)
        viewer.go(toChange: 0)
        try press(viewer, shift: true)
        #expect(texts(in: viewer).contains("First change in the first file"))
    }

    @Test func buttonsFollowTheSameRules() throws {
        let (_, viewer, files) = makeViewer()
        let all = buttons(of: viewer)
        let previous = try #require(all.first { $0.toolTip?.hasPrefix("Previous") == true })
        let next = try #require(all.first { $0.toolTip?.hasPrefix("Next") == true })
        viewer.go(toChange: 1)
        next.performClick(nil)
        #expect(texts(in: viewer).contains("Press F7 again to go to b.bin"))
        next.performClick(nil)
        #expect(viewer.document?.path == "b.bin")
        // В файле без изменений кнопки включены, пока есть соседи.
        #expect(previous.isEnabled && next.isEnabled)
        files.index = 2
        viewer.show(files.document(2), selectionEnabled: false)
        #expect(previous.isEnabled && next.isEnabled)
    }

    @Test func viewerWithoutNavigationOnlyBeeps() throws {
        let (_, viewer, _) = makeViewer()
        viewer.fileNavigation = nil
        viewer.go(toChange: 1)
        #expect(!viewer.goToNextChange())
        #expect(!texts(in: viewer).contains("Last change in the last file"))
    }

    /// Порядок списка сменился (дерево / список, свёрнутый каталог), пока переход взведён.
    @Test func refreshDisarmsWhenTheNeighborChanged() throws {
        let (_, viewer, files) = makeViewer()
        viewer.go(toChange: 1)
        try press(viewer)
        #expect(texts(in: viewer).contains("Press F7 again to go to b.bin"))
        viewer.refreshFileNavigation()
        #expect(texts(in: viewer).contains("Press F7 again to go to b.bin"), "сосед тот же — взвод остаётся")

        viewer.fileNavigation = DiffFileNavigation(
            neighborName: { $0 == .forward ? "c.txt" : nil }, open: { files.opened.append($0) })
        #expect(!texts(in: viewer).contains { $0.hasPrefix("Press") })
        try press(viewer)
        #expect(files.opened.isEmpty, "нужно снова два нажатия")
        #expect(texts(in: viewer).contains("Press F7 again to go to c.txt"))
    }

    /// Сосед с тем же именем, но другой файл — тоже смена.
    @Test func armedStepDoesNotOpenAnotherFileWithTheSameName() throws {
        let (_, viewer, files) = makeViewer()
        final class Neighbor { var id = "x/index.ts" }
        let neighbor = Neighbor()
        viewer.fileNavigation = DiffFileNavigation(
            neighborName: { _ in "index.ts" }, neighborID: { _ in neighbor.id },
            open: { files.opened.append($0) })
        viewer.go(toChange: 1)
        try press(viewer)
        neighbor.id = "y/index.ts"
        try press(viewer)
        #expect(files.opened.isEmpty, "второе нажатие после смены соседа только взводит заново")
        try press(viewer)
        #expect(files.opened == [.forward])
    }

    @Test func refreshClearsTheEdgeMessageWhenANeighborAppears() throws {
        let (_, viewer, files) = makeViewer()
        files.index = 2
        viewer.show(files.document(2), selectionEnabled: false)
        viewer.go(toChange: 2)
        try press(viewer)
        #expect(texts(in: viewer).contains("Last change in the last file"))
        files.index = 0
        viewer.refreshFileNavigation()
        #expect(!texts(in: viewer).contains("Last change in the last file"))
    }

    @Test func stepsWaitWhileTheNeighborIsLoading() throws {
        let (_, viewer, files) = makeViewer()
        viewer.go(toChange: 1)
        try press(viewer)
        viewer.showMessage("Loading…", path: "b.bin", isLoading: true)
        try press(viewer)
        #expect(files.opened.isEmpty)
    }
}
