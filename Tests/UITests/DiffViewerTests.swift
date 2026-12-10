import AppKit
import Core
import Foundation
import Testing
@testable import UI

/// Фейковый порт: отдаёт заранее заданный дифф.
private struct FakeDiffReader: DiffReading {
    var diffs: [FileDiff]

    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { diffs }

    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
}

@MainActor
@Suite struct DiffViewerTests {
    /// Файл на `count` строк, полный контекст; каждая 10-я строка заменена, каждая 50-я удалена,
    /// после каждой 70-й добавлена строка.
    static func bigDiff(count: Int) -> FileDiff {
        var lines: [DiffLine] = []
        var newCount = 0
        for number in 1...count {
            let original = "    let value\(number) = compute(\(number), factor: 42) // line \(number)"
            if number % 50 == 0 {
                lines.append(DiffLine(.removed, original))
                continue
            }
            if number % 10 == 0 {
                lines.append(DiffLine(.removed, original))
                lines.append(DiffLine(.added, "    let value\(number) = compute(\(number) + 1, factor: 43) // line \(number)"))
            } else {
                lines.append(DiffLine(.context, original))
            }
            newCount += 1
            if number % 70 == 0 {
                lines.append(DiffLine(.added, "    print(value\(number))"))
                newCount += 1
            }
        }
        return FileDiff(
            oldPath: "big.swift", newPath: "big.swift", change: .modified, oldMode: "100644", newMode: "100644",
            hunks: [DiffHunk(oldStart: 1, oldCount: count, newStart: 1, newCount: newCount, lines: lines)])
    }

    private static let small = FileDiff(
        oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 5, lines: [
            DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
            DiffLine(.removed, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
        ])])

    private func makeViewer(size: NSSize = NSSize(width: 900, height: 600)) -> (NSWindow, DiffViewerView) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let viewer = DiffViewerView(frame: NSRect(origin: .zero, size: size))
        window.contentView = viewer
        viewer.layoutSubtreeIfNeeded()
        return (window, viewer)
    }

    private func leftScroll(of viewer: DiffViewerView) -> NSScrollView {
        viewer.subviews.compactMap { $0 as? NSScrollView }[0]
    }

    private func rightScroll(of viewer: DiffViewerView) -> NSScrollView {
        viewer.subviews.compactMap { $0 as? NSScrollView }[1]
    }

    @Test func checkboxesToggleBlocksAndReportSelection() throws {
        let (_, viewer) = makeViewer()
        let document = DiffDocument(diff: Self.small)
        viewer.show(document, selectionEnabled: true)
        #expect(viewer.isSelectionEnabled)
        #expect(viewer.selection == .all(in: document))

        var reported: DiffSelection?
        viewer.onSelectionChange = { reported = $0 }
        let gutter = try #require(viewer.subviews.compactMap { $0 as? DiffGutterView }.first)
        // Клик по флажку блока 1 (удаление d) снимает его.
        let rect = gutter.checkboxRect(forBlock: 1)
        let point = gutter.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: gutter.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        gutter.mouseDown(with: event)
        #expect(reported?.state(of: 1, in: document) == .off)
        #expect(reported?.state(of: 0, in: document) == .on)
        #expect(viewer.selection == reported)
    }

    @Test func commitSourceHasNoCheckboxes() {
        let (_, viewer) = makeViewer()
        viewer.show(DiffDocument(diff: Self.small), selectionEnabled: false)
        #expect(!viewer.isSelectionEnabled)
        #expect(viewer.selection.isEmpty)
    }

    @Test func f7NavigatesChangesAndShiftF7GoesBack() throws {
        let (_, viewer) = makeViewer(size: NSSize(width: 900, height: 300))
        let document = DiffDocument(diff: Self.bigDiff(count: 500))
        viewer.show(document, selectionEnabled: true)

        func press(shift: Bool) throws {
            let key = String(Character(UnicodeScalar(NSF7FunctionKey)!))
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? [.shift, .function] : [.function],
                timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 98))
            viewer.keyDown(with: event)
        }
        try press(shift: false)
        #expect(viewer.currentChange == 0)
        try press(shift: false)
        try press(shift: false)
        #expect(viewer.currentChange == 2)
        try press(shift: true)
        #expect(viewer.currentChange == 1)
        // Переход прокручивает к блоку: он в видимой области.
        let clip = leftScroll(of: viewer).contentView.bounds
        let rowY = CGFloat(document.blocks[1].sideBySideRows.lowerBound) * DiffMetrics(font: .editor()).rowHeight
        #expect(clip.minY <= rowY && rowY <= clip.maxY)
        #expect(viewer.go(toChange: document.blocks.count - 1))
        #expect(!viewer.goToNextChange())
    }

    @Test func panesScrollTogether() {
        let (_, viewer) = makeViewer(size: NSSize(width: 900, height: 300))
        viewer.show(DiffDocument(diff: Self.bigDiff(count: 500)), selectionEnabled: false)
        let left = leftScroll(of: viewer)
        let right = rightScroll(of: viewer)
        right.contentView.scroll(to: NSPoint(x: 0, y: 1234))
        right.reflectScrolledClipView(right.contentView)
        #expect(left.contentView.bounds.origin.y == 1234)
        left.contentView.scroll(to: NSPoint(x: 0, y: 456))
        #expect(right.contentView.bounds.origin.y == 456)
    }

    @Test func unifiedLayoutHidesRightPaneAndKeepsPosition() {
        let (_, viewer) = makeViewer(size: NSSize(width: 900, height: 300))
        let document = DiffDocument(diff: Self.bigDiff(count: 500))
        viewer.show(document, selectionEnabled: true)
        viewer.go(toChange: 10)
        viewer.layoutMode = .unified
        #expect(rightScroll(of: viewer).isHidden)
        #expect(viewer.currentChange == 10)
        let clip = leftScroll(of: viewer).contentView.bounds
        let rowY = CGFloat(document.blocks[10].unifiedRows.lowerBound) * DiffMetrics(font: .editor()).rowHeight
        #expect(clip.minY <= rowY && rowY <= clip.maxY)
        viewer.layoutMode = .sideBySide
        #expect(!rightScroll(of: viewer).isHidden)
    }

    @Test func controllerLoadsThroughPortAndReportsCommitScope() async {
        let controller = DiffViewerController(reader: FakeDiffReader(diffs: [Self.small]))
        var reported: DiffCommitScope?
        controller.onCommitScopeChange = { _, scope in reported = scope }
        controller.show(.workingTree("f.txt"))
        await controller.waitUntilLoaded()
        #expect(controller.view.document?.blocks.count == 3)
        guard case .lines(let selection) = reported else {
            Issue.record("expected lines scope, got \(String(describing: reported))")
            return
        }
        #expect(selection.lines.count == 4)

        let empty = DiffViewerController(reader: FakeDiffReader(diffs: []))
        var emptyScope: DiffCommitScope?
        empty.onCommitScopeChange = { _, scope in emptyScope = scope }
        empty.show(.workingTree("f.txt"))
        await empty.waitUntilLoaded()
        #expect(empty.view.document == nil)
        #expect(emptyScope == DiffCommitScope.none)
    }

    /// Новый файл нельзя выбрать частично: панели коммита сообщается «файл целиком»,
    /// а не пустой выбор, который выглядел бы как «ничего не выбрано».
    @Test func fileWithoutPartialSelectionReportsWholeFile() async {
        let added = FileDiff(
            oldPath: nil, newPath: "new.txt", change: .added,
            hunks: [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, lines: [DiffLine(.added, "x")])])
        let controller = DiffViewerController(reader: FakeDiffReader(diffs: [added]))
        var reported: DiffCommitScope?
        controller.onCommitScopeChange = { _, scope in reported = scope }
        controller.show(.untracked("new.txt"))
        await controller.waitUntilLoaded()
        #expect(reported == .wholeFile)
        #expect(!controller.view.isSelectionEnabled)

        controller.show(.commit(ObjectID("abc"), "new.txt"))
        await controller.waitUntilLoaded()
        #expect(reported == DiffCommitScope.none)
    }

    @Test func loadErrorReportsNothingToCommit() async {
        struct Failing: DiffReading {
            func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
                throw GitError(kind: .commandFailed, message: "boom")
            }
            func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
        }
        let controller = DiffViewerController(reader: Failing())
        var reported: DiffCommitScope?
        controller.onCommitScopeChange = { _, scope in reported = scope }
        controller.show(.workingTree("f.txt"))
        await controller.waitUntilLoaded()
        #expect(reported == DiffCommitScope.none)
    }

    /// Перечитывание после правки файла не включает обратно снятый пользователем блок.
    @Test func reloadKeepsUncheckedBlocks() async {
        final class Box: @unchecked Sendable { var diffs: [FileDiff] = [] }
        struct Reader: DiffReading {
            let box: Box
            func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { box.diffs }
            func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
        }
        let box = Box()
        box.diffs = [Self.small]
        let controller = DiffViewerController(reader: Reader(box: box))
        controller.show(.workingTree("f.txt"))
        await controller.waitUntilLoaded()
        let document = controller.view.document!
        var selection = controller.view.selection
        selection.set(block: 1, selected: false, in: document)
        controller.view.selection = selection

        // В начало файла добавлена строка: блоки сдвинулись, появился новый блок 0.
        box.diffs = [FileDiff(
            oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
            hunks: [DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 6, lines: [
                DiffLine(.added, "top"), DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"),
                DiffLine(.context, "c"), DiffLine(.removed, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
            ])])]
        var reported: DiffCommitScope?
        controller.onCommitScopeChange = { _, scope in reported = scope }
        controller.reload()
        await controller.waitUntilLoaded()
        let reloaded = controller.view.document!
        #expect(reloaded.blocks.count == 4)
        guard case .lines(let carried) = reported else {
            Issue.record("expected lines scope")
            return
        }
        #expect(carried.state(of: 0, in: reloaded) == .on)
        #expect(carried.state(of: 1, in: reloaded) == .on)
        #expect(carried.state(of: 2, in: reloaded) == .off)
        #expect(carried.state(of: 3, in: reloaded) == .on)
    }

    /// Переключение вида, когда сверху строка-пропуск, ведёт к соседней строке файла.
    @Test func layoutSwitchFromGapRowStaysNearby() {
        var lines: [DiffLine] = []
        for number in 1...200 {
            lines.append(number % 20 == 0 ? DiffLine(.removed, "x\(number)") : DiffLine(.context, "x\(number)"))
        }
        let early = DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [
            DiffLine(.removed, "a"), DiffLine(.added, "A"),
        ])
        let late = DiffHunk(oldStart: 500, oldCount: 200, newStart: 500, newCount: 190, lines: lines)
        let document = DiffDocument(diff: FileDiff(
            oldPath: "f", newPath: "f", change: .modified, oldMode: "100644", newMode: "100644", hunks: [early, late]))
        let (_, viewer) = makeViewer(size: NSSize(width: 900, height: 300))
        viewer.show(document, selectionEnabled: false)
        viewer.layoutMode = .unified
        // В unified строка 2 — пропуск между чанками. После переключения — около начала, а не в конце.
        let rowHeight = DiffMetrics(font: .editor()).rowHeight
        let clip = leftScroll(of: viewer).contentView
        clip.scroll(to: NSPoint(x: 0, y: 2 * rowHeight))
        viewer.layoutMode = .sideBySide
        #expect(leftScroll(of: viewer).contentView.bounds.origin.y < 5 * rowHeight)
    }

    /// Приёмка: документ 5k строк строится, показывается и первый экран рисуется в бюджет.
    /// Чтение диффа git меряет GitTests (`fiveThousandLineFileLoadsWithinBudget`).
    @Test func fiveThousandLineDiffOpensWithinBudget() throws {
        let diff = Self.bigDiff(count: 5_000)
        let (window, viewer) = makeViewer(size: NSSize(width: 1200, height: 800))
        // Бюджет 100 мс: вторая половина AC «5k строк < 300 мс» (git + разбор + документ —
        // 200 мс в GitTests). Меряется процессорное время главного потока, а не wall-clock:
        // работа синхронная и однопоточная (wall ≈ CPU на свободной машине), а параллельные
        // тесты `make test` растягивают wall-clock. Медиана из пяти замеров после прогрева.
        var cpuSamples: [Duration] = []
        var wallSamples: [Duration] = []
        for run in 0..<6 {
            viewer.show(DiffDocument(diff: Self.small), selectionEnabled: true)
            render(viewer)
            let started = ContinuousClock.now
            let cpu = Self.threadCPU {
                let document = DiffDocument(diff: diff)
                viewer.show(document, selectionEnabled: true)
                render(viewer)
            }
            if run > 0 {
                cpuSamples.append(cpu)
                wallSamples.append(ContinuousClock.now - started)
            }
        }
        let elapsed = cpuSamples.sorted()[cpuSamples.count / 2]
        let wall = wallSamples.sorted()[wallSamples.count / 2]
        print("DIFF-PERF document+show+render 5k lines: cpu median \(elapsed), wall median \(wall)")
        #expect(viewer.document?.sideBySide.count ?? 0 >= 5_000)
        #expect(elapsed < .milliseconds(100))

        if let path = ProcessInfo.processInfo.environment["DIFF_SNAPSHOT_DIR"] {
            viewer.go(toChange: 3)
            for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                window.appearance = NSAppearance(named: appearance)
                try snapshot(viewer, to: URL(fileURLWithPath: path).appendingPathComponent("diff-\(name).png"))
            }
            viewer.layoutMode = .unified
            try snapshot(viewer, to: URL(fileURLWithPath: path).appendingPathComponent("diff-unified.png"))
        }
    }

    /// Процессорное время текущего потока на работу.
    private static func threadCPU(_ work: () -> Void) -> Duration {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
    }

    private func render(_ viewer: DiffViewerView) {
        viewer.layoutSubtreeIfNeeded()
        guard let rep = viewer.bitmapImageRepForCachingDisplay(in: viewer.bounds) else { return }
        viewer.cacheDisplay(in: viewer.bounds, to: rep)
    }

    private func snapshot(_ viewer: DiffViewerView, to url: URL) throws {
        viewer.layoutSubtreeIfNeeded()
        let rep = try #require(viewer.bitmapImageRepForCachingDisplay(in: viewer.bounds))
        viewer.cacheDisplay(in: viewer.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }
}
