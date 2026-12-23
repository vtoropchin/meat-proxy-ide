import AppKit
import Core

/// Вкладка Markdown-файла: редактор исходника и предпросмотр. Режим общий для приложения
/// (`MarkdownViewModeModel`); редактор существует во всех режимах — буфер, undo, автосохранение
/// и внешние изменения не зависят от того, что показано.
@MainActor
final class MarkdownPane: NSView, EditorTabContent {
    let editor: EditorPane
    let preview: MarkdownPreviewView
    let split: MarkdownSplitView
    private let mode: MarkdownViewModeModel
    private let refresh: DelayedRefresh
    private var appliedMode: MarkdownViewMode?
    /// Исходник менялся, пока предпросмотр был скрыт.
    private var isStale = true
    /// Ведёт предпросмотр: его крутил пользователь, исходник идёт следом. TextKit 2 уточняет высоты
    /// и сдвигает исходник ещё и позже — этот сдвиг предпросмотр двигать не должен. Ведущим снова
    /// становится исходник, когда его крутят, в нём перемещают курсор или правят текст.
    private var previewLeads = false

    init(
        editor: EditorPane, mode: MarkdownViewModeModel, session: EditorSession,
        openFile: @escaping (RepoPath) -> Void,
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        diagrams: DiagramLibrary? = nil,
        refresh: DelayedRefresh = DelayedRefresh(delay: .milliseconds(300))
    ) {
        self.editor = editor
        self.mode = mode
        self.refresh = refresh
        preview = MarkdownPreviewView(path: editor.document.path, diagrams: diagrams)
        split = MarkdownSplitView(leading: editor, trailing: preview)
        super.init(frame: .zero)
        preview.readFile = { [weak session] path, limit in await session?.fileBytes(path, maxBytes: limit) }
        preview.openLink = { link in
            switch link {
            case .external(let address): URL(string: address).map(openURL)
            case .file(let path): openFile(path)
            case .anchor, .ignored: break
            }
        }
        preview.didRender = { [weak self] in self?.syncScroll() }
        preview.didScroll = { [weak self] in self?.syncSourceScroll() }

        split.translatesAutoresizingMaskIntoConstraints = false
        addSubview(split)
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: leadingAnchor),
            split.trailingAnchor.constraint(equalTo: trailingAnchor),
            split.topAnchor.constraint(equalTo: topAnchor),
            split.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        editor.textDidChangeHandler = { [weak self] in self?.sourceChanged() }
        // Переход к позиции (Find in Files) в «Preview» не виден: режим становится «Split».
        editor.willRevealHandler = { [weak self] in
            guard let self, self.mode.mode == .preview else { return }
            self.mode.select(.split)
            self.apply(.split)
        }
        let clip = editor.sourceScrollView.contentView
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceDidScroll), name: NSView.boundsDidChangeNotification, object: clip)
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(sourceTakesLead), name: name, object: editor.sourceScrollView)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceTakesLead), name: NSTextView.didChangeSelectionNotification,
            object: editor.textView)
        apply(mode.mode)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func focus() {
        if mode.mode == .preview, editor.placeholder == nil {
            window?.makeFirstResponder(preview.textView)
        } else {
            editor.focus()
        }
    }

    /// Показать режим; повторный тот же режим ничего не делает.
    func apply(_ newMode: MarkdownViewMode) {
        // Бинарный или слишком большой файл — только заглушка редактора.
        let effective = editor.placeholder == nil ? newMode : .source
        guard effective != appliedMode else { return }
        appliedMode = effective
        let responder = window?.firstResponder as? NSView
        let hadFocus = responder?.isDescendant(of: self) == true
        editor.isHidden = !effective.showsSource
        preview.isHidden = !effective.showsPreview
        split.needsLayout = true
        split.layoutSubtreeIfNeeded()
        if effective.showsPreview, isStale { renderNow() }
        // Фокус в скрытом тексте принимал бы набор вслепую.
        if hadFocus {
            if let responder, !effective.showsSource, responder.isDescendant(of: editor) {
                window?.makeFirstResponder(preview.textView)
            } else if let responder, !effective.showsPreview, responder.isDescendant(of: preview) {
                editor.focus()
            }
        }
    }

    private func sourceChanged() {
        // Заглушка могла появиться или исчезнуть после перечитывания с диска.
        apply(mode.mode)
        isStale = true
        guard appliedMode?.showsPreview == true else { return }
        refresh.schedule { [weak self] in self?.renderNow() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isStale, appliedMode?.showsPreview == true { renderNow() }
    }

    private func renderNow() {
        // Скрытая вкладка (не в окне) отрисуется при показе.
        guard window != nil else { return }
        refresh.cancel()
        isStale = false
        let text = editor.textView.string
        Task { await preview.show(text) }
    }

    @objc private func sourceDidScroll() {
        // Page Up/Down прокручивает исходник, не двигая курсор.
        if previewLeads, window?.firstResponder === editor.textView, NSApp.currentEvent?.type == .keyDown {
            previewLeads = false
        }
        syncScroll()
    }

    /// `didLiveScroll` приходит уже после сдвига, поэтому предпросмотр догоняет здесь.
    @objc private func sourceTakesLead() {
        guard previewLeads else { return }
        previewLeads = false
        syncScroll()
    }

    /// Split: та же доля прокрутки, что у исходника.
    private func syncScroll() {
        guard appliedMode == .split, !previewLeads else { return }
        let clip = editor.sourceScrollView.contentView
        let y = ScrollProportion.offset(
            of: clip.bounds.minY, content: editor.textView.frame.height, viewport: clip.bounds.height,
            targetContent: preview.contentHeight, targetViewport: preview.scrollView.contentView.bounds.height)
        preview.follow(toY: y)
    }

    /// Split: исходник идёт за предпросмотром, который крутит пользователь.
    private func syncSourceScroll() {
        guard appliedMode == .split else { return }
        previewLeads = true
        let clip = editor.sourceScrollView.contentView
        let previewClip = preview.scrollView.contentView
        let content = preview.contentHeight
        // Второй проход — по высоте, уточнённой раскладкой нового места.
        for _ in 0..<2 {
            let y = ScrollProportion.offset(
                of: previewClip.bounds.minY, content: content, viewport: previewClip.bounds.height,
                targetContent: editor.textView.frame.height, targetViewport: clip.bounds.height)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            editor.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        editor.sourceScrollView.reflectScrolledClipView(clip)
    }

    /// Команды редактора, доступные и из предпросмотра (Show Diff).
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if action == #selector(EditorPane.showDiff(_:)) { return editor }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}
