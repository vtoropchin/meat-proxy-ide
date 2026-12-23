import AppKit
import Core
import SwiftUI

/// Центральная область окна: вкладки открытых файлов и preview-вкладка диффа,
/// содержимое выбранной.
///
/// Подключается в Main: `registry.setEditorArea { EditorAreaView.make(context: $0) }`.
/// Сверху — баннеры внешних изменений открытых файлов с несохранёнными правками
/// (`context.openFiles.conflicts`).
public struct EditorAreaView: View {
    let session: EditorSession
    let repository: Repository?
    let root: RepositoryRoot
    let openFiles: OpenFilesMonitor?
    let markdownMode: MarkdownViewModeModel
    let diagrams: DiagramLibrary?
    let openFile: @MainActor (RepoPath) -> Void
    let browsers: [WebBrowser]
    let openInBrowser: @MainActor (RepoPath, WebBrowser) -> Void
    let sourceJump: DiffSourceJumpAction
    let diffNavigation: @MainActor (DiffTab) -> DiffFileNavigation?
    let commitWorkflow: CommitWorkflow?

    public init(context: ProjectContext) {
        session = context.editor
        repository = context.repository
        root = context.root
        openFiles = context.openFiles
        markdownMode = context.markdownViewMode
        diagrams = context.diagrams
        openFile = { [weak context] path in context?.openFile(path) }
        sourceJump = context.diffSourceJump
        diffNavigation = { [weak context] tab in context?.diffNavigation(for: tab) }
        commitWorkflow = context.commitWorkflow
        browsers = context.browserOpening.installedBrowsers
        openInBrowser = { [weak context] path, browser in context?.openInBrowser([path], in: browser) }
    }

    /// Вью для `PanelRegistry.setEditorArea`.
    @MainActor
    public static func make(context: ProjectContext) -> NSView {
        NSHostingView(rootView: EditorAreaView(context: context))
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let openFiles {
                ForEach(openFiles.conflicts) { conflict in
                    ExternalChangeBanner(conflict: conflict) { resolution in
                        session.resolveConflict(conflict, resolution, in: openFiles)
                    }
                }
            }
            if !session.tabs.isEmpty {
                EditorTabBar(session: session, markdownMode: markdownMode)
            }
            if let failure = session.openFailure {
                EditorMessageBar(text: failure.error.message, symbol: "exclamationmark.triangle.fill") {
                    session.dismissOpenFailure()
                }
            }
            if let document = session.selected, let error = document.saveError {
                EditorMessageBar(text: String(localized: "Not saved: \(error.message)", table: "UIWorkspace", comment: "Editor message bar; %@ is the error"), symbol: "exclamationmark.triangle.fill", dismiss: nil)
            } else if let document = session.selected, document.isDeletedOnDisk {
                EditorMessageBar(text: String(localized: "File deleted from disk; ⌘S will create it again", table: "UIWorkspace", comment: "Editor message bar"), symbol: "trash", dismiss: nil)
            }
            ZStack {
                EditorPanesRepresentable(
                    session: session, reader: repository?.reader, markdownMode: markdownMode,
                    openFile: openFile, browsers: browsers, openInBrowser: openInBrowser, sourceJump: sourceJump,
                    diffNavigation: diffNavigation, commitWorkflow: commitWorkflow, diagrams: diagrams)
                if session.tabs.isEmpty {
                    EmptyEditorView()
                }
            }
        }
        .background(Color.theme(.editorBackground))
        // Файлы, перетащенные из Finder, открываются во вкладках (только из этого репозитория).
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.filter(\.isFileURL).compactMap { root.relativePath(ofFile: $0.standardizedFileURL.path) }
            guard !paths.isEmpty else { return false }
            Task { for path in paths { await session.open(path) } }
            return true
        }
        // Новый HEAD (коммит, checkout, pull) — пересчитать отметки на полях.
        .task(id: repository?.status?.branch.head) {
            await session.refreshBaselines()
        }
    }
}

/// Полоса вкладок.
struct EditorTabBar: View {
    let session: EditorSession
    let markdownMode: MarkdownViewModeModel

    var body: some View {
        HStack(spacing: 0) {
            tabStrip
            if session.selectedPath.map(MarkdownFile.matches) == true {
                MarkdownModePicker(model: markdownMode)
            }
        }
        .frame(height: 30)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) { Color.theme(.separator).frame(height: 1) }
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(session.documents) { document in
                    EditorTabView(
                        title: document.title, toolTip: document.path.rawValue,
                        isItalic: !document.isEditable && document.loadedText != nil,
                        hasUnsavedChanges: document.hasUnsavedChanges, isSelected: document.path == session.selectedPath
                    ) {
                        session.select(document.path)
                    } close: {
                        session.closeAsking(document.path, in: NSApp.keyWindow)
                    }
                }
                if let diff = session.diff {
                    EditorTabView(
                        title: diff.title, toolTip: diff.toolTip, isItalic: true, hasUnsavedChanges: false,
                        isSelected: session.selectedTab == .diff
                    ) {
                        // Щелчок по вкладке — фокус в дифф (F7, ⌘W); открытие из списка фокус не берёт.
                        session.select(.diff)
                        session.requestDiffFocus()
                    } close: {
                        session.closeDiff()
                    }
                }
            }
        }
    }
}

/// Переключатель режима Markdown-вкладки: исходник, исходник и предпросмотр, предпросмотр.
struct MarkdownModePicker: View {
    let model: MarkdownViewModeModel

    var body: some View {
        Picker(String(localized: "Markdown View Mode", table: "UIWorkspace", comment: "Accessibility label of the mode picker"), selection: Binding(get: { model.mode }, set: { model.select($0) })) {
            ForEach(MarkdownViewMode.allCases, id: \.self) { mode in
                Image(systemName: mode.symbol)
                    .accessibilityLabel(mode.title)
                    .help(mode.title)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .padding(.horizontal, 8)
    }
}

extension MarkdownViewMode {
    var title: String {
        switch self {
        case .source: String(localized: "Source", table: "UIWorkspace", comment: "Markdown view mode")
        case .split: String(localized: "Split", table: "UIWorkspace", comment: "Markdown view mode")
        case .preview: String(localized: "Preview", table: "UIWorkspace", comment: "Markdown view mode")
        }
    }

    var symbol: String {
        switch self {
        case .source: "chevron.left.forwardslash.chevron.right"
        case .split: "rectangle.split.2x1"
        case .preview: "eye"
        }
    }
}

/// Вкладка полосы: файл или дифф (курсив — только просмотр).
struct EditorTabView: View {
    let title: String
    let toolTip: String
    let isItalic: Bool
    let hasUnsavedChanges: Bool
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HoverRow(isSelected: isSelected, idle: .panelBackground, selected: .editorBackground) { isHovered in
            tab(isHovered: isHovered)
        }
        .overlay(alignment: .bottom) {
            if isSelected { Color.theme(.accent).frame(height: 2) }
        }
        .onTapGesture(perform: select)
        .help(toolTip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(hasUnsavedChanges ? String(localized: "\(title), modified", table: "UIWorkspace", comment: "Accessibility label of an editor tab with unsaved changes; %@ is the tab title") : title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func tab(isHovered: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .italic(isItalic)
                .foregroundStyle(Color.theme(isSelected ? .textPrimary : .textSecondary))
                .lineLimit(1)
            Button(action: close) {
                Image(systemName: hasUnsavedChanges && !isHovered ? "circle.fill" : "xmark")
                    .font(.system(size: hasUnsavedChanges && !isHovered ? 6 : 9, weight: .semibold))
            }
            .buttonStyle(.icon(.square(18)))
            .foregroundStyle(Color.theme(.textSecondary))
            .help(ButtonTooltip.text(String(localized: "Close Tab", table: "UIWorkspace", comment: "Tab close button"), command: isSelected ? .closeTab : nil))
            .accessibilityLabel(String(localized: "Close Tab", table: "UIWorkspace", comment: "Tab close button"))
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
    }
}

/// Сообщение над текстом.
struct EditorMessageBar: View {
    let text: String
    let symbol: String
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Color.theme(.statusWarning))
            Text(text).font(.system(size: 12)).foregroundStyle(Color.theme(.textPrimary)).lineLimit(2)
            Spacer(minLength: 8)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.icon)
                    .foregroundStyle(Color.theme(.textSecondary))
                    .help(String(localized: "Dismiss", table: "UIWorkspace", comment: "Message bar close button"))
                    .accessibilityLabel(String(localized: "Dismiss", table: "UIWorkspace", comment: "Message bar close button"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) { Color.theme(.separator).frame(height: 1) }
    }
}

struct EmptyEditorView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text").font(.system(size: 28, weight: .light))
            Text("Open a file from the project tree", tableName: "UIWorkspace").font(.system(size: 13))
        }
        .foregroundStyle(Color.theme(.textDisabled))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.editorBackground))
    }
}

/// AppKit-контейнер панелей вкладок: по панели на открытый файл (буфер, undo, прокрутка
/// сохраняются при переключении) и панель диффа, в иерархии — только выбранная.
struct EditorPanesRepresentable: NSViewRepresentable {
    let session: EditorSession
    let reader: (any DiffReading)?
    let markdownMode: MarkdownViewModeModel
    let openFile: @MainActor (RepoPath) -> Void
    let browsers: [WebBrowser]
    let openInBrowser: @MainActor (RepoPath, WebBrowser) -> Void
    var sourceJump: DiffSourceJumpAction?
    var diffNavigation: (@MainActor (DiffTab) -> DiffFileNavigation?)?
    var commitWorkflow: CommitWorkflow?
    var diagrams: DiagramLibrary?

    func makeNSView(context: Context) -> EditorPanesContainer {
        EditorPanesContainer(
            session: session, reader: reader, markdownMode: markdownMode, openFile: openFile,
            browsers: browsers, openInBrowser: openInBrowser, sourceJump: sourceJump,
            diffNavigation: diffNavigation, commitWorkflow: commitWorkflow, diagrams: diagrams)
    }

    func updateNSView(_ nsView: EditorPanesContainer, context: Context) {}
}

@MainActor
final class EditorPanesContainer: NSView {
    private let session: EditorSession
    private let reader: (any DiffReading)?
    private let markdownMode: MarkdownViewModeModel
    private let openFile: @MainActor (RepoPath) -> Void
    private let browsers: [WebBrowser]
    private let openInBrowser: @MainActor (RepoPath, WebBrowser) -> Void
    private let sourceJump: DiffSourceJumpAction?
    private let diffNavigation: (@MainActor (DiffTab) -> DiffFileNavigation?)?
    private let commitWorkflow: CommitWorkflow?
    private let diagrams: DiagramLibrary?
    /// Панель иконок браузеров; есть, пока выбрана вкладка HTML-файла.
    private(set) var browserBar: BrowserIconBar?
    private var browserBarTop: NSLayoutConstraint?
    private var panes: [RepoPath: any EditorTabContent] = [:]
    /// Панель диффа: создаётся при первом показе, освобождается с закрытием вкладки.
    private(set) var diffPane: DiffPane?
    private(set) weak var shown: NSView?
    /// Последний выполненный запрос фокуса (`EditorSession.diffFocusRequests`).
    private var handledFocusRequests: Int

    init(
        session: EditorSession, reader: (any DiffReading)?, markdownMode: MarkdownViewModeModel = MarkdownViewModeModel(),
        openFile: @escaping @MainActor (RepoPath) -> Void = { _ in }, browsers: [WebBrowser] = [],
        openInBrowser: @escaping @MainActor (RepoPath, WebBrowser) -> Void = { _, _ in },
        sourceJump: DiffSourceJumpAction? = nil,
        diffNavigation: (@MainActor (DiffTab) -> DiffFileNavigation?)? = nil,
        commitWorkflow: CommitWorkflow? = nil, diagrams: DiagramLibrary? = nil
    ) {
        self.commitWorkflow = commitWorkflow
        self.diagrams = diagrams
        handledFocusRequests = session.diffFocusRequests
        self.sourceJump = sourceJump
        self.diffNavigation = diffNavigation
        self.browsers = browsers
        self.openInBrowser = openInBrowser
        self.session = session
        self.reader = reader
        self.markdownMode = markdownMode
        self.openFile = openFile
        super.init(frame: .zero)
        track()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func track() {
        // До чтений: список изменений догоняет репозиторий и без открытой панели коммита.
        if session.diff?.content == .localChanges { commitWorkflow?.sync() }
        withObservationTracking {
            _ = session.diffFocusRequests
            sync(documents: session.documents, selectedTab: session.selectedTab, diff: session.diff)
            let mode = markdownMode.mode
            for case let pane as MarkdownPane in panes.values { pane.apply(mode) }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func sync(documents: [EditorDocument], selectedTab: EditorTab?, diff: DiffTab?) {
        // Закрытые вкладки освобождают свои панели.
        let open = Set(documents.map(\.path))
        for (path, pane) in panes where !open.contains(path) || pane.editor.document !== session.document(for: path) {
            pane.removeFromSuperview()
            (pane as? MarkdownPane)?.preview.close()
            panes[path] = nil
        }
        // Запрос фокуса, не дождавшийся показа, снимает уход на другую вкладку.
        if selectedTab != .diff { handledFocusRequests = session.diffFocusRequests }
        // Вкладка диффа бывает только в окне с репозиторием. Скрытая не перечитывается: догонит при показе.
        if let diff, let reader {
            if selectedTab == .diff {
                let pane = diffPane ?? DiffPane(reader: reader, sourceJump: sourceJump, workflow: commitWorkflow)
                diffPane = pane
                pane.show(diff, navigation: diffNavigation?(diff))
            }
        } else if let pane = diffPane {
            pane.removeFromSuperview()
            diffPane = nil
        }
        let pane: NSView
        // Дифф фокус не забирает: выбор файлов в списке продолжается стрелками.
        var focus: (() -> Void)?
        switch selectedTab {
        case .diff:
            guard let diffPane = diffPane else { return hideShown() }
            pane = diffPane
        case .file(let path):
            guard let selected = session.document(for: path) else { return hideShown() }
            let editorPane = panes[path] ?? makeContent(for: selected)
            pane = editorPane
            focus = { editorPane.focus() }
        case nil:
            return hideShown()
        }
        defer { updateBrowserBar(for: selectedTab) }
        guard pane !== shown else { return applyDiffFocus() }
        shown?.removeFromSuperview()
        pane.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pane)
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: trailingAnchor),
            pane.topAnchor.constraint(equalTo: topAnchor),
            pane.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        shown = pane
        focus?()
        applyDiffFocus()
    }

    private func makeContent(for document: EditorDocument) -> any EditorTabContent {
        let editor = EditorPane(document: document, session: session)
        editor.topInsetDidChange = { [weak self] in self?.positionBrowserBar() }
        let content: any EditorTabContent =
            MarkdownFile.matches(document.path)
            ? MarkdownPane(editor: editor, mode: markdownMode, session: session, openFile: openFile, diagrams: diagrams)
            : editor
        panes[document.path] = content
        return content
    }

    /// Отдать фокус вкладке диффа, если его просили (⌘D, щелчок по полосе вкладок).
    private func applyDiffFocus() {
        guard handledFocusRequests != session.diffFocusRequests, let pane = diffPane, shown === pane, let window
        else { return }
        handledFocusRequests = session.diffFocusRequests
        window.makeFirstResponder(pane.viewer.view)
    }

    private func hideShown() {
        shown?.removeFromSuperview()
        shown = nil
        updateBrowserBar(for: nil)
    }

    /// Панель браузеров — поверх панели выбранной HTML-вкладки.
    private func updateBrowserBar(for tab: EditorTab?) {
        guard case .file(let path) = tab, HTMLFile.matches(path), !browsers.isEmpty else {
            browserBar?.removeFromSuperview()
            browserBar = nil
            return
        }
        let bar = browserBar ?? BrowserIconBar(browsers: browsers) { [weak self] browser in
            guard let self, let path = session.selectedPath else { return }
            openInBrowser(path, browser)
        }
        browserBar = bar
        if bar.superview !== self || subviews.last !== bar {
            bar.removeFromSuperview()
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            let top = bar.topAnchor.constraint(equalTo: topAnchor)
            browserBarTop = top
            NSLayoutConstraint.activate([
                top,
                // Отступ оставляет свободным вертикальный скроллер.
                bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            ])
        }
        positionBrowserBar()
    }

    /// Панель иконок — под строкой поиска вкладки, если она открыта.
    private func positionBrowserBar() {
        guard browserBar != nil, let path = session.selectedPath else { return }
        browserBarTop?.constant = 6 + (panes[path]?.editor.topInset ?? 0)
    }
}
