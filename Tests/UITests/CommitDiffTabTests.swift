import AppKit
import Core
import Observation
import Testing
@testable import UI

/// Дифф файла коммита: три блока изменений для F7.
private struct CommitDiffReader: DiffReading {
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        [FileDiff(
            oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
            hunks: [DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 5, lines: [
                DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
                DiffLine(.removed, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
            ])])]
    }

    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
}

private struct NoFiles: TextFileAccess {
    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        throw EditorFileError(kind: .notFound, message: "нет")
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

/// «Список файлов лога» с меняющимся порядком.
@MainActor
@Observable
private final class FileOrder {
    var files: [RepoPath] = ["a.swift", "b.swift"]
}

/// Preview-вкладка диффа коммита в центральной области (`EditorPanesContainer`).
@MainActor
@Suite(.serialized) struct CommitDiffTabTests {
    private func makeArea() -> (EditorSession, EditorPanesContainer, NSWindow, NSTextField) {
        let session = EditorSession(files: NoFiles(), baseline: nil)
        let container = EditorPanesContainer(session: session, reader: CommitDiffReader())
        // Поле — «список файлов лога»: фокус пользователя до открытия диффа.
        let field = NSTextField()
        let root = NSStackView(views: [field, container])
        root.orientation = .vertical
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.makeFirstResponder(field)
        return (session, container, window, field)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func commitDiffTabShowsViewerWithoutStealingFocus() async throws {
        let (session, container, window, field) = makeArea()
        defer { window.close() }
        let commit = ObjectID("1234567890ab")
        session.showCommitDiff(commit, "a.swift")
        await settle()

        let pane = try #require(container.commitDiffPane)
        #expect(container.shown === pane)
        #expect(pane.viewer.source == .commit(commit, "a.swift"))
        #expect(window.firstResponder === field.currentEditor() || window.firstResponder === field,
                "выбор в логе продолжается стрелками")

        // Тот же файл коммита: та же панель, без перезагрузки; другой — та же панель, новый источник.
        session.showCommitDiff(commit, "a.swift")
        await settle()
        #expect(container.commitDiffPane === pane)
        session.showCommitDiff(commit, "b.swift")
        await settle()
        #expect(container.commitDiffPane === pane)
        #expect(pane.viewer.source == .commit(commit, "b.swift"))
    }

    @Test func f7NavigatesChangesInCommitDiffTab() async throws {
        let (session, container, window, _) = makeArea()
        defer { window.close() }
        session.showCommitDiff(ObjectID("abc"), "a.swift")
        await settle()
        let pane = try #require(container.commitDiffPane)
        await pane.viewer.waitUntilLoaded()
        let viewer = pane.viewer.view

        func press(shift: Bool) throws {
            let key = String(Character(UnicodeScalar(NSF7FunctionKey)!))
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? [.shift, .function] : [.function],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 98))
            viewer.keyDown(with: event)
        }
        try press(shift: false)
        try press(shift: false)
        #expect(viewer.currentChange == 1)
        try press(shift: true)
        #expect(viewer.currentChange == 0)
    }

    /// Общая сборка перехода по списку файлов (лог, PR/MR, Push).
    @Test func fileListNavigationNamesTheNeighbourAndOpensIt() {
        var opened: [RepoPath] = []
        let navigation = DiffFileNavigation(
            neighbor: { $0 == .forward ? "src/b.swift" : nil },
            open: { opened.append($0) })
        #expect(navigation.neighborName(.forward) == "b.swift")
        #expect(navigation.neighborID(.forward) == "src/b.swift")
        #expect(navigation.neighborName(.backward) == nil)
        navigation.open(.backward)
        navigation.open(.forward)
        #expect(opened == ["src/b.swift"])
    }

    /// F7 на последнем изменении: подсказка, второе нажатие открывает следующий файл коммита
    /// (встраивание отдаёт соседа), вход — на первом изменении.
    @Test func f7AtTheEdgeOpensTheNextFileOfTheCommit() async throws {
        let session = EditorSession(files: NoFiles(), baseline: nil)
        let files: [RepoPath] = ["a.swift", "b.swift"]
        let container = EditorPanesContainer(
            session: session, reader: CommitDiffReader(),
            commitDiffNavigation: { tab in
                DiffFileNavigation(
                    neighborName: { direction in
                        DiffFileStepping.neighbor(of: tab.path, in: files, direction: direction)?.fileName
                    },
                    open: { direction in
                        guard let next = DiffFileStepping.neighbor(of: tab.path, in: files, direction: direction)
                        else { return }
                        session.showCommitDiff(tab.commit, next)
                    })
            })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer { window.close() }
        let commit = ObjectID("abc")
        session.showCommitDiff(commit, "a.swift")
        await settle()
        let pane = try #require(container.commitDiffPane)
        await pane.viewer.waitUntilLoaded()
        let viewer = pane.viewer.view
        func press() throws {
            let key = String(Character(UnicodeScalar(NSF7FunctionKey)!))
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 98))
            viewer.keyDown(with: event)
        }
        viewer.go(toChange: 2)
        try press()
        #expect(pane.viewer.source == .commit(commit, "a.swift"))
        try press()
        await settle()
        await pane.viewer.waitUntilLoaded()
        #expect(pane.viewer.source == .commit(commit, "b.swift"))
        #expect(session.commitDiff?.path == "b.swift")
        #expect(viewer.currentChange == 0)
        // У последнего файла соседа нет: край списка.
        viewer.go(toChange: 2)
        try press()
        #expect(pane.viewer.source == .commit(commit, "b.swift"))
    }

    /// Видимый порядок файлов сменился (дерево / список, свёрнутый каталог): подсказка взвода
    /// про прежнего соседа снимается без действий в диффе.
    @Test func orderChangeInTheLogDisarmsTheCommitDiff() async throws {
        let session = EditorSession(files: NoFiles(), baseline: nil)
        let order = FileOrder()
        let container = EditorPanesContainer(
            session: session, reader: CommitDiffReader(),
            commitDiffNavigation: { tab in
                @MainActor func neighbor(_ direction: DiffStepDirection) -> RepoPath? {
                    DiffFileStepping.neighbor(of: tab.path, in: order.files, direction: direction)
                }
                return DiffFileNavigation(
                    neighborName: { neighbor($0)?.fileName },
                    neighborID: { neighbor($0)?.rawValue },
                    open: { _ in })
            })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer { window.close() }
        session.showCommitDiff(ObjectID("abc"), "a.swift")
        await settle()
        let pane = try #require(container.commitDiffPane)
        await pane.viewer.waitUntilLoaded()
        let viewer = pane.viewer.view
        func texts(in view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        viewer.go(toChange: 2)
        viewer.goToNextChange()
        #expect(texts(in: viewer).contains("Press F7 again to go to b.swift"))

        order.files = ["b.swift", "a.swift"]
        await settle()
        #expect(!texts(in: viewer).contains { $0.hasPrefix("Press") })

        order.files = ["a.swift", "c.swift"]
        await settle()
        viewer.goToNextChange()
        #expect(texts(in: viewer).contains("Press F7 again to go to c.swift"))
    }

    /// Закрытие вкладки диффа (кнопка на полосе, ⌘W): панель освобождается, окно остаётся;
    /// следующий выбор открывает вкладку снова. ⌘W целиком — `CloseTabCommandTests`.
    @Test func closingCommitDiffTabReleasesPaneAndKeepsWindow() async throws {
        let (session, container, window, _) = makeArea()
        defer { window.close() }
        window.orderFront(nil)
        session.showCommitDiff(ObjectID("abc"), "a.swift")
        await settle()
        #expect(container.commitDiffPane != nil)
        session.closeCommitDiff()
        await settle()
        #expect(session.commitDiff == nil && session.tabs.isEmpty)
        #expect(container.commitDiffPane == nil, "панель освобождена")
        #expect(container.shown == nil)
        #expect(window.isVisible, "окно не закрыто")

        // Закрытая вкладка снова открывается следующим выбором.
        session.showCommitDiff(ObjectID("abc"), "a.swift")
        await settle()
        #expect(container.shown === container.commitDiffPane)
    }

    /// Щелчок по вкладке диффа на полосе вкладок отдаёт ей фокус: F7 и ⌘W работают сразу.
    @Test func selectingCommitDiffTabFromTabBarFocusesViewer() async throws {
        let (session, container, window, field) = makeArea()
        defer { window.close() }
        session.showCommitDiff(ObjectID("abc"), "a.swift")
        await settle()
        let pane = try #require(container.commitDiffPane)
        #expect(window.firstResponder !== pane.viewer.view, "открытие из лога фокус не берёт")

        // Уже показанная вкладка — фокус сразу.
        session.select(.commitDiff)
        container.focusCommitDiff()
        #expect(window.firstResponder === pane.viewer.view)

        // Вкладка ещё не показана (выбор применяется асинхронно) — фокус при показе.
        window.makeFirstResponder(field)
        session.showCommitDiff(ObjectID("abc"), "b.swift")
        await settle()
        container.focusCommitDiff()
        #expect(window.firstResponder === pane.viewer.view)
    }
}
