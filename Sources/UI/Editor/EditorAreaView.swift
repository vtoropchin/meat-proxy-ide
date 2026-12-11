import AppKit
import Core
import SwiftUI

/// Центральная область окна: вкладки открытых файлов и preview-вкладка диффа файла коммита,
/// содержимое выбранной.
///
/// Подключается в Main: `registry.setEditorArea { EditorAreaView.make(context: $0) }`.
/// Сверху — баннеры внешних изменений открытых файлов с несохранёнными правками
/// (`context.openFiles.conflicts`).
public struct EditorAreaView: View {
    let session: EditorSession
    let repository: Repository
    let openFiles: OpenFilesMonitor?
    /// Связь полосы вкладок с панелями: выбор вкладки диффа щелчком отдаёт ей фокус.
    @State private var panes = EditorPanesLink()

    public init(context: ProjectContext) {
        session = context.editor
        repository = context.repository
        openFiles = context.openFiles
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
                EditorTabBar(session: session, panes: panes)
            }
            if let failure = session.openFailure {
                EditorMessageBar(text: failure.error.message, symbol: "exclamationmark.triangle.fill") {
                    session.dismissOpenFailure()
                }
            }
            if let document = session.selected, let error = document.saveError {
                EditorMessageBar(text: "Не сохранено: \(error.message)", symbol: "exclamationmark.triangle.fill", dismiss: nil)
            } else if let document = session.selected, document.isDeletedOnDisk {
                EditorMessageBar(text: "Файл удалён с диска; ⌘S создаст его заново", symbol: "trash", dismiss: nil)
            }
            ZStack {
                EditorPanesRepresentable(session: session, reader: repository.reader, link: panes)
                if session.tabs.isEmpty {
                    EmptyEditorView()
                }
            }
        }
        .background(Color.theme(.editorBackground))
        // Файлы, перетащенные из Finder, открываются во вкладках (только из этого репозитория).
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.filter(\.isFileURL).compactMap { repository.root.relativePath(ofFile: $0.standardizedFileURL.path) }
            guard !paths.isEmpty else { return false }
            Task { for path in paths { await session.open(path) } }
            return true
        }
        // Новый HEAD (коммит, checkout, pull) — пересчитать отметки на полях.
        .task(id: repository.status?.branch.head) {
            await session.refreshBaselines()
        }
    }
}

/// Полоса вкладок.
struct EditorTabBar: View {
    let session: EditorSession
    let panes: EditorPanesLink

    var body: some View {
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
                if let diff = session.commitDiff {
                    EditorTabView(
                        title: diff.title, toolTip: diff.toolTip, isItalic: true, hasUnsavedChanges: false,
                        isSelected: session.selectedTab == .commitDiff
                    ) {
                        // Щелчок по вкладке — фокус в дифф (F7, ⌘W); открытие из лога фокус не берёт.
                        session.select(.commitDiff)
                        panes.container?.focusCommitDiff()
                    } close: {
                        session.closeCommitDiff()
                    }
                }
            }
        }
        .frame(height: 30)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) { Color.theme(.separator).frame(height: 1) }
    }
}

/// Вкладка полосы: файл или дифф коммита (курсив — только просмотр).
struct EditorTabView: View {
    let title: String
    let toolTip: String
    let isItalic: Bool
    let hasUnsavedChanges: Bool
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .italic(isItalic)
                .foregroundStyle(Color.theme(isSelected ? .textPrimary : .textSecondary))
                .lineLimit(1)
            Button(action: close) {
                Image(systemName: hasUnsavedChanges && !isHovered ? "circle.fill" : "xmark")
                    .font(.system(size: hasUnsavedChanges && !isHovered ? 6 : 9, weight: .semibold))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.theme(.textSecondary))
            .help("Закрыть")
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(Color.theme(isSelected ? .editorBackground : (isHovered ? .hoverBackground : .panelBackground)))
        .overlay(alignment: .bottom) {
            if isSelected { Color.theme(.accent).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { isHovered = $0 }
        .help(toolTip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title + (hasUnsavedChanges ? ", изменён" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain)
                    .foregroundStyle(Color.theme(.textSecondary))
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
            Text("Откройте файл в дереве проекта").font(.system(size: 13))
        }
        .foregroundStyle(Color.theme(.textDisabled))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.editorBackground))
    }
}

/// AppKit-контейнер панелей вкладок: по панели на открытый файл (буфер, undo, прокрутка
/// сохраняются при переключении) и панель диффа коммита, в иерархии — только выбранная.
struct EditorPanesRepresentable: NSViewRepresentable {
    let session: EditorSession
    let reader: any DiffReading
    let link: EditorPanesLink

    func makeNSView(context: Context) -> EditorPanesContainer {
        let container = EditorPanesContainer(session: session, reader: reader)
        link.container = container
        return container
    }

    func updateNSView(_ nsView: EditorPanesContainer, context: Context) {}
}

/// Ссылка SwiftUI-полосы вкладок на AppKit-контейнер панелей.
@MainActor
final class EditorPanesLink {
    weak var container: EditorPanesContainer?
}

@MainActor
final class EditorPanesContainer: NSView {
    private let session: EditorSession
    private let reader: any DiffReading
    private var panes: [RepoPath: EditorPane] = [:]
    /// Панель диффа коммита: создаётся при первом показе, освобождается с закрытием вкладки.
    private(set) var commitDiffPane: CommitDiffPane?
    private(set) weak var shown: NSView?
    /// Вкладку диффа выбрали щелчком: фокус в дифф, как только панель покажется.
    private var wantsCommitDiffFocus = false

    init(session: EditorSession, reader: any DiffReading) {
        self.session = session
        self.reader = reader
        super.init(frame: .zero)
        track()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func track() {
        withObservationTracking {
            sync(documents: session.documents, selectedTab: session.selectedTab, commitDiff: session.commitDiff)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func sync(documents: [EditorDocument], selectedTab: EditorTab?, commitDiff: CommitDiffTab?) {
        // Закрытые вкладки освобождают свои панели.
        let open = Set(documents.map(\.path))
        for (path, pane) in panes where !open.contains(path) || pane.document !== session.document(for: path) {
            pane.removeFromSuperview()
            panes[path] = nil
        }
        if selectedTab != .commitDiff { wantsCommitDiffFocus = false }
        if let commitDiff {
            if commitDiffPane == nil { commitDiffPane = CommitDiffPane(reader: reader, session: session) }
            commitDiffPane?.show(commitDiff)
        } else if let pane = commitDiffPane {
            pane.removeFromSuperview()
            commitDiffPane = nil
        }
        let pane: NSView
        // Дифф коммита фокус не забирает: выбор файлов в логе продолжается стрелками.
        var focus: (() -> Void)?
        switch selectedTab {
        case .commitDiff:
            guard let diffPane = commitDiffPane else { return hideShown() }
            pane = diffPane
        case .file(let path):
            guard let selected = session.document(for: path) else { return hideShown() }
            let editorPane = panes[path] ?? {
                let pane = EditorPane(document: selected, session: session)
                panes[path] = pane
                return pane
            }()
            pane = editorPane
            focus = { editorPane.focus() }
        case nil:
            return hideShown()
        }
        guard pane !== shown else { return applyCommitDiffFocus() }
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
        applyCommitDiffFocus()
    }

    /// Отдать фокус вкладке диффа коммита (выбор щелчком по полосе вкладок): сразу, если она
    /// показана, иначе при показе.
    func focusCommitDiff() {
        wantsCommitDiffFocus = true
        applyCommitDiffFocus()
    }

    private func applyCommitDiffFocus() {
        guard wantsCommitDiffFocus, let pane = commitDiffPane, shown === pane, let window else { return }
        wantsCommitDiffFocus = false
        window.makeFirstResponder(pane.viewer.view)
    }

    private func hideShown() {
        shown?.removeFromSuperview()
        shown = nil
    }
}

/// Панель preview-вкладки диффа файла коммита: встроенный `DiffViewerController`
/// (`DiffSource.commit`, только просмотр). F7/⇧F7 обрабатывает вьюер, ⌘W (Close Window по
/// цепочке ответчиков) при фокусе во вкладке закрывает вкладку, а не окно.
@MainActor
final class CommitDiffPane: NSView {
    let viewer: DiffViewerController
    private weak var session: EditorSession?

    init(reader: any DiffReading, session: EditorSession) {
        viewer = DiffViewerController(reader: reader)
        self.session = session
        super.init(frame: .zero)
        let view = viewer.view
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Показать дифф вкладки; тот же файл коммита не перечитывается.
    func show(_ tab: CommitDiffTab) {
        let source = DiffSource.commit(tab.commit, tab.path)
        guard viewer.source != source else { return }
        viewer.show(source)
    }

    /// ⌘W при фокусе во вкладке диффа: закрыть вкладку.
    @objc func performClose(_ sender: Any?) {
        session?.closeCommitDiff()
    }
}
