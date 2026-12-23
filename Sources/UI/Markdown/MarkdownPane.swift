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
        syncScroll()
    }

    /// Split: та же доля прокрутки, что у исходника.
    private func syncScroll() {
        guard appliedMode == .split else { return }
        let clip = editor.sourceScrollView.contentView
        let y = ScrollProportion.offset(
            of: clip.bounds.minY, content: editor.textView.frame.height, viewport: clip.bounds.height,
            targetContent: preview.contentHeight, targetViewport: preview.scrollView.contentView.bounds.height)
        preview.scroll(toY: y)
    }

    /// Команды редактора, доступные и из предпросмотра (Show Diff).
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if action == #selector(EditorPane.showDiff(_:)) { return editor }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}
