import AppKit
import Core
import Testing
@testable import UI

@Suite struct LineIndexTests {
    @Test func linesAndOffsets() {
        let index = LineIndex("ab\ncd\n\nxyz" as NSString)
        #expect(index.starts == [0, 3, 6, 7])
        #expect(index.lineCount == 4)
        #expect(index.line(containing: 0) == 0)
        #expect(index.line(containing: 2) == 0)
        #expect(index.line(containing: 3) == 1)
        #expect(index.line(containing: 6) == 2)
        #expect(index.line(containing: 10) == 3)
        #expect(index.offset(of: TextPosition(line: 2, column: 2)) == 4)
        // Колонка за концом строки — конец строки; строка за концом файла — последняя.
        #expect(index.offset(of: TextPosition(line: 1, column: 99)) == 2)
        #expect(index.offset(of: TextPosition(line: 99, column: 2)) == 8)
        #expect(index.offset(of: TextPosition(line: 4, column: 99)) == 10)
    }

    @Test func crlfLineEndExcludesCarriageReturn() {
        let index = LineIndex("ab\r\ncd\r\n" as NSString)
        #expect(index.starts == [0, 4, 8])
        #expect(index.offset(of: TextPosition(line: 1, column: 99)) == 2)
        #expect(index.offset(of: TextPosition(line: 2, column: 99)) == 6)
    }

    @Test func widestLineCountsTabsAndWideCharacters() {
        #expect(LineIndex("ab\nabcd\r\nx" as NSString).widestLineColumns == 4)
        #expect(LineIndex("\tx\nабв" as NSString).widestLineColumns == 9)
        #expect(LineIndex("абв" as NSString).widestLineColumns == 6)
        #expect(LineIndex("" as NSString).widestLineColumns == 0)
    }

    @Test func emptyAndChunkBoundaries() {
        #expect(LineIndex("" as NSString).starts == [0])
        let long = String(repeating: "x", count: 16_383) + "\n" + "y"
        #expect(LineIndex(long as NSString).starts == [0, 16_384])
    }
}

/// Файлы в памяти для UI-тестов.
private struct MemoryFiles: TextFileAccess {
    let files: [RepoPath: String]

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let text = files[path] else { throw EditorFileError(kind: .notFound, message: "нет") }
        return .content(Array(text.utf8))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

/// Подсветка-заглушка: все вхождения `let` — ключевое слово.
private struct LetHighlighter: SyntaxHighlighting {
    func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        let utf16 = Array(text.utf16)
        let needle = Array("let".utf16)
        guard utf16.count >= needle.count else { return [] }
        return (0...(utf16.count - needle.count)).compactMap { start in
            Array(utf16[start..<(start + needle.count)]) == needle
                ? SyntaxSpan(range: start..<(start + needle.count), kind: .keyword) : nil
        }
    }
}

@MainActor
@Suite(.serialized) struct EditorPaneTests {
    private static let tenThousandLines = (1...10_000)
        .map { "    let value\($0) = compute(\($0)) // line \($0) of a long generated file" }
        .joined(separator: "\n") + "\n"

    private func openPane(_ files: [RepoPath: String], highlighter: (any SyntaxHighlighting)? = nil) async throws
        -> (EditorSession, EditorPane, NSWindow)
    {
        let session = EditorSession(files: MemoryFiles(files: files), baseline: nil, highlighter: highlighter)
        await session.open(try #require(files.keys.first))
        let document = try #require(session.selected)
        let pane = EditorPane(document: document, session: session)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = pane
        window.layoutIfNeeded()
        return (session, pane, window)
    }

    @Test func bufferIsExposedToModelAndEditsMarkDocumentDirty() async throws {
        let (session, pane, _) = try await openPane(["a.swift": "let a = 1\n"])
        #expect(pane.textView.string == "let a = 1\n")
        #expect(pane.textView.isEditable)
        pane.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(session.selected?.hasUnsavedChanges == true)
        #expect(session.selected?.textSource?() == "xlet a = 1\n")
    }

    /// Rename/Move файла открытой вкладки: панель пересоздаётся для нового пути с текстом буфера.
    @Test func relocatedTabShowsTheUnsavedBufferText() async throws {
        let session = EditorSession(files: MemoryFiles(files: ["a.swift": "let a = 1\n"]), baseline: nil)
        await session.open("a.swift")
        let container = EditorPanesContainer(session: session, reader: nil)
        let pane = try #require(container.shown as? EditorPane)
        pane.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        session.relocateTabs(from: "a.swift", to: "b.swift")
        for _ in 0..<200 where (container.shown as? EditorPane)?.document.path != "b.swift" {
            try await Task.sleep(for: .milliseconds(5))
        }
        let moved = try #require(container.shown as? EditorPane)
        #expect(moved.document.path == "b.swift")
        #expect(moved.textView.string == "xlet a = 1\n")
        #expect(moved.document.hasUnsavedChanges)
    }

    @Test func eachTabHasItsOwnUndoStack() async throws {
        let session = EditorSession(files: MemoryFiles(files: ["a": "a", "b": "b"]), baseline: nil)
        await session.open("a")
        await session.open("b")
        let first = EditorPane(document: try #require(session.document(for: "a")), session: session)
        let second = EditorPane(document: try #require(session.document(for: "b")), session: session)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = first
        first.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        window.contentView = second
        let firstUndo = try #require(first.textView.undoManager)
        let secondUndo = try #require(second.textView.undoManager)
        #expect(firstUndo !== secondUndo)
        #expect(firstUndo !== window.undoManager)
        #expect(!secondUndo.canUndo)
        #expect(firstUndo.canUndo)
    }

    /// ⌘F/⌘R/⌘L — команды реестра (`Command.editorCommands`), без своей обработки клавиш.
    @Test func editorShortcutsComeFromCommandRegistry() {
        let catalog = CommandRegistry.standard.registering(Command.editorCommands).catalog(keymap: .jetBrainsMacOS)
        #expect(catalog.issues.isEmpty)
        #expect(catalog.shortcut(for: .editorSaveAll) == .stroke("s", [.command]))
        #expect(catalog.shortcut(for: .editorFind) == .stroke("f", [.command]))
        #expect(catalog.shortcut(for: .editorReplace) == .stroke("r", [.command]))
        #expect(catalog.shortcut(for: .editorGoToLine) == .stroke("l", [.command]))
        let paneHandler = class_getMethodImplementation(EditorPane.self, #selector(NSView.performKeyEquivalent(with:)))
        let viewHandler = class_getMethodImplementation(NSView.self, #selector(NSView.performKeyEquivalent(with:)))
        #expect(paneHandler == viewHandler, "панель не перехватывает сочетания в обход меню")
    }

    @Test func findCommandReachesPaneThroughResponderChain() async throws {
        let (_, pane, window) = try await openPane(["a.swift": "let a = 1\n"])
        window.makeFirstResponder(pane.textView)
        let scrollView = try #require(pane.textView.enclosingScrollView)
        #expect(!scrollView.isFindBarVisible)
        #expect(pane.textView.tryToPerform(#selector(EditorPane.editorFind(_:)), with: nil))
        #expect(scrollView.isFindBarVisible)
    }

    @Test func saveAllCommandNeedsProjectWindow() async throws {
        let (session, pane, _) = try await openPane(["a.swift": "a"])
        let command = try #require(Command.editorCommands.first { $0.id == .editorSaveAll })
        guard case .perform(let isEnabled, _) = command.action else { Issue.record("Save All — своё действие"); return }
        #expect(!isEnabled(CommandContext(windows: nil, projectWindow: nil)))
        pane.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(session.hasUnsavedChanges)
    }

    @Test func binaryFileShowsPlaceholder() async throws {
        let (_, pane, _) = try await openPane(["bin": "a\u{0}b"])
        #expect(pane.placeholder != nil)
    }

    @Test func highlighterColorsSpans() async throws {
        let (_, pane, _) = try await openPane(["a.swift": "let a = 1\n"], highlighter: LetHighlighter())
        for _ in 0..<100 where pane.textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            != NSColor.theme(.syntaxKeyword)
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        let color = pane.textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color == NSColor.theme(.syntaxKeyword))
    }

    @Test func revealMovesCaretToLine() async throws {
        let (session, pane, _) = try await openPane(["a.txt": "one\ntwo\nthree\n"])
        session.reveal(TextPosition(line: 3, column: 2), in: "a.txt")
        for _ in 0..<100 where session.selected?.revealRequest != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(pane.textView.selectedRange().location == 9)
        #expect(session.selected?.revealRequest == nil)
    }

    /// Бюджет памяти: TextKit 2 размечает только видимое, а длинные строки не переносятся.
    /// Контейнер огромной ширины размечал весь файл (≈ 50 МБ на подсвеченный файл в 2500 строк).
    @Test func longFileLaysOutOnlyVisibleLinesWithoutWrapping() async throws {
        let longLine = "    let wide = \"" + String(repeating: "w", count: 400) + "\""
        let text = Self.tenThousandLines + longLine + "\n"
        let (_, pane, window) = try await openPane(["big.swift": text], highlighter: LetHighlighter())
        window.displayIfNeeded()
        let layoutManager = try #require(pane.textView.textLayoutManager)
        func census() -> (laidOut: Int, wrapped: Int) {
            var laidOut = 0
            var wrapped = 0
            layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: []) { fragment in
                if fragment.state != .none {
                    laidOut += 1
                    // Пустая строка после последнего перевода строки — не перенос.
                    if fragment.textLineFragments.filter({ $0.characterRange.length > 0 }).count > 1 { wrapped += 1 }
                }
                return true
            }
            return (laidOut, wrapped)
        }
        let initial = census()
        #expect(initial.laidOut < 1_000, "laid out \(initial.laidOut) of 10 001 lines")
        #expect(initial.wrapped == 0)
        let font = try #require(pane.textView.font)
        let lineWidth = (longLine as NSString).size(withAttributes: [.font: font]).width
        #expect(pane.textView.frame.width > lineWidth, "text width \(pane.textView.frame.width) < line \(lineWidth)")

        // Прокрутка к длинной строке в конце: она размечена одной строкой, без переноса.
        pane.textView.scrollRangeToVisible(NSRange(location: (text as NSString).length - 2, length: 0))
        window.displayIfNeeded()
        let scrolled = census()
        #expect(scrolled.wrapped == 0)
        #expect(scrolled.laidOut < 2_000)

        // Программная прокрутка за оценённый конец документа не раскладывает весь файл.
        let clip = try #require(pane.textView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: pane.textView.frame.height * 3))
        #expect(clip.bounds.minY < pane.textView.frame.maxY, "прокрутка за концом документа")
        window.displayIfNeeded()
        #expect(census().laidOut < 2_000)

        // Вью шире видимой области не сжимается меньше неё и растёт при правке длинной строки.
        let before = pane.textView.frame.width
        pane.textView.insertText(String(repeating: "z", count: 600), replacementRange: NSRange(location: 0, length: 0))
        #expect(pane.textView.frame.width > before)
    }

    /// Дрожание у края: при прокрутке жестом AppKit сам уводит начало за границы документа
    /// (резиновая отдача) и зовёт `scroll(to:)` на каждом кадре. Клип-вью, возвращающее точку
    /// к краю, спорит с потоком прокрутки, и текст дёргается туда-обратно.
    @Test func elasticOverscrollIsNotClampedDuringLiveScroll() async throws {
        let (_, pane, _) = try await openPane(["a.swift": Self.tenThousandLines])
        let scrollView = try #require(pane.textView.enclosingScrollView)
        let clip = scrollView.contentView
        let edge = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: clip.bounds.size)).origin
        let beyond = NSPoint(x: edge.x - 20, y: edge.y - 20)

        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        clip.scroll(to: beyond)
        #expect(clip.bounds.origin == beyond, "отдача за край во время жеста: \(clip.bounds.origin)")
        // Повторное присваивание того же отступа не возвращает точку к краю.
        let insets = clip.contentInsets
        clip.contentInsets = insets
        #expect(clip.bounds.origin == beyond, "тот же отступ во время жеста: \(clip.bounds.origin)")

        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        clip.scroll(to: beyond)
        #expect(clip.bounds.origin == edge, "вне жеста — снова в границах: \(clip.bounds.origin)")

        // Вкладку убрали из окна посреди жеста — конец прокрутки не придёт, ограничение возвращается.
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        pane.window?.contentView = NSView()
        clip.scroll(to: beyond)
        #expect(clip.bounds.origin == edge, "после снятия с окна: \(clip.bounds.origin)")
    }

    /// Поле номеров лежит поверх клип-вью (левый `contentInsets`), поэтому левый край текста —
    /// начало `-contentInsets.left`, а не ноль. Иначе первые символы строк скрыты под полем.
    private func leftEdge(_ pane: EditorPane) throws -> (origin: CGFloat, inset: CGFloat) {
        let clip = try #require(pane.textView.enclosingScrollView?.contentView)
        #expect(clip.contentInsets.left == pane.gutter.ruleThickness)
        return (clip.bounds.minX, clip.contentInsets.left)
    }

    private static let wideFile = String(repeating: "x", count: 400) + "\nabc\n"

    @Test func fileWiderThanViewOpensAtLeftEdge() async throws {
        let (_, pane, window) = try await openPane(["a.swift": Self.wideFile])
        window.displayIfNeeded()
        var edge = try leftEdge(pane)
        #expect(edge.origin == -edge.inset, "текст под полем номеров: \(edge.origin) при поле \(edge.inset)")

        // Повторный показ вкладки и ресайз края не теряют.
        window.contentView = NSView()
        window.contentView = pane
        window.setContentSize(NSSize(width: 500, height: 400))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        edge = try leftEdge(pane)
        #expect(edge.origin == -edge.inset, "после повторного показа и ресайза: \(edge.origin)")
    }

    /// Короткие строки не дают горизонтальной прокрутки: ширина текста не включает поле номеров.
    @Test func narrowFileDoesNotScrollHorizontally() async throws {
        let (_, pane, window) = try await openPane(["a.swift": "let a = 1\n"])
        window.displayIfNeeded()
        let clip = try #require(pane.textView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 1000, y: 0))
        let edge = try leftEdge(pane)
        #expect(edge.origin == -edge.inset, "короткий файл уехал под поле: \(edge.origin)")
    }

    /// Поле номеров растёт с разрядами: у левого края смещение следует за ним, а прокрученная
    /// вправо область не прыгает.
    @Test func gutterGrowthKeepsHorizontalPosition() async throws {
        let (_, pane, window) = try await openPane(["a.swift": Self.wideFile])
        window.displayIfNeeded()
        let clip = try #require(pane.textView.enclosingScrollView?.contentView)
        let narrow = clip.contentInsets.left
        pane.textView.insertText(String(repeating: "\n", count: 2_000), replacementRange: NSRange(location: 401, length: 0))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        var edge = try leftEdge(pane)
        #expect(edge.inset > narrow)
        #expect(edge.origin == -edge.inset, "после роста поля: \(edge.origin) при поле \(edge.inset)")

        // Вставка текста прокрутила бы к курсору сама, поэтому поле расширяется напрямую.
        clip.scroll(to: NSPoint(x: 300, y: 0))
        pane.gutter.ruleThickness = edge.inset + 20
        window.layoutIfNeeded()
        window.displayIfNeeded()
        edge = try leftEdge(pane)
        #expect(edge.origin == 300, "прокрутка вправо сбита: \(edge.origin)")
    }

    /// Сценарий пользователя целиком: окно проекта, вкладка открывается через `EditorSession`,
    /// файл с длинными строками и полем номеров в 4 разряда. Первый символ строки должен быть
    /// правее поля номеров — при открытии, после второй вкладки и при возврате к первой.
    @Test func longLinesFileOpensInProjectWindowWithLineStartsVisible() async throws {
        let longLine = { (n: Int) in "line \(n) " + String(repeating: "abcdefghij", count: 30) }
        let files = MemoryFiles(files: [
            "many.swift": (1...3_000).map(longLine).joined(separator: "\n") + "\n",
            "few.swift": (1...50).map(longLine).joined(separator: "\n") + "\n",
        ])
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.withEditorArea { EditorAreaView.make(context: $0) },
            layoutStore: MemoryLayoutStore(),
            makeRepository: { Repository(root: RepositoryRoot(path: $0.path), git: StubGit()) },
            makeEditor: { _, _ in EditorSession(files: files, baseline: nil, highlighter: LetHighlighter()) })
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/meatproxyide-editor-test"), environment: environment)
        defer { controller.close() }
        let window = try #require(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1400, height: 900))
        window.layoutIfNeeded()

        func settle() async throws {
            // Панели вкладок создаёт и меняет задача на главном акторе; подсветка — асинхронно.
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            window.displayIfNeeded()
        }
        func shownPane() throws -> EditorPane {
            func find(_ view: NSView) -> EditorPane? {
                (view as? EditorPane) ?? view.subviews.lazy.compactMap(find).first
            }
            let root = try #require(window.contentView)
            return try #require(find(root))
        }
        func expectLineStartsVisible(_ pane: EditorPane, _ step: String) throws {
            let scrollView = try #require(pane.textView.enclosingScrollView)
            let padding = pane.textView.textContainer?.lineFragmentPadding ?? 0
            let firstColumn = NSPoint(x: pane.textView.textContainerOrigin.x + padding, y: 0)
            let x = scrollView.convert(firstColumn, from: pane.textView).x
            #expect(pane.textView.frame.width > scrollView.contentSize.width, "\(step): строки не шире окна")
            #expect(
                x >= pane.gutter.frame.maxX,
                "\(step): начало строки x=\(x) под полем номеров до \(pane.gutter.frame.maxX), начало \(scrollView.contentView.bounds.minX)")
        }

        await controller.context.editor.open("many.swift")
        try await settle()
        let many = try shownPane()
        #expect(many.gutter.ruleThickness > 40)
        try expectLineStartsVisible(many, "открытие")

        await controller.context.editor.open("few.swift")
        try await settle()
        try expectLineStartsVisible(try shownPane(), "вторая вкладка")

        controller.context.editor.select("many.swift")
        try await settle()
        #expect(try shownPane() === many)
        try expectLineStartsVisible(many, "возврат к первой вкладке")
    }

    /// Приёмка: файл в 10 000 строк открывается и прокручивается плавно. Проверяется время
    /// открытия и время каждого шага прокрутки с раскладкой видимой области и полем номеров.
    @Test func tenThousandLineFileOpensAndScrollsFast() async throws {
        let clock = ContinuousClock()
        var opened: (EditorSession, EditorPane, NSWindow)?
        let openTime = try await clock.measure {
            opened = try await openPane(["big.swift": Self.tenThousandLines])
            opened?.2.displayIfNeeded()
        }
        let (_, pane, window) = try #require(opened)
        #expect(pane.textView.isEditable)
        print("editor-acceptance: open 10k lines \(openTime)")
        // Запас на параллельный прогон тестов; в одиночку — около 0,3 с.
        #expect(openTime < .seconds(1), "open: \(openTime)")

        let scrollView = try #require(pane.textView.enclosingScrollView)
        let documentHeight = pane.textView.bounds.height
        #expect(documentHeight > 10_000 * 10, "height: \(documentHeight)")
        var steps: [Duration] = []
        for step in 0...40 {
            let y = documentHeight * CGFloat(step) / 40
            steps.append(clock.measure {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                window.displayIfNeeded()
            })
        }
        steps.sort()
        let median = steps[steps.count / 2], worst = steps[steps.count - 1]
        print("editor-acceptance: scroll step median \(median), worst \(worst)")
        // 60 кадров в секунду — 16 мс на кадр; прыжки через весь файл — с запасом. Медиана, а не
        // худший шаг: отдельный шаг на занятом раннере CI бывает дольше из-за нагрузки, а не кода.
        #expect(median < .milliseconds(50), "median scroll step: \(median)")
        #expect(worst < .seconds(1), "scroll step does not hang: \(worst)")
        pane.gutter.updateThickness()
        #expect(pane.gutter.ruleThickness > 30)
        // Без обрезки заливка поля номеров закрашивала текст (dirtyRect шире линейки).
        #expect(pane.gutter.clipsToBounds)
    }
}
