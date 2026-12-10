import AppKit
import Core
import SwiftUI

/// Центральная область окна: вкладки открытых файлов и текст выбранной.
///
/// Подключается в Main: `registry.setEditorArea { EditorAreaView.make(context: $0) }`.
/// Сверху — баннеры внешних изменений открытых файлов с несохранёнными правками
/// (`context.openFiles.conflicts`).
public struct EditorAreaView: View {
    let session: EditorSession
    let repository: Repository
    let openFiles: OpenFilesMonitor?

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
            if !session.documents.isEmpty {
                EditorTabBar(session: session)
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
                EditorPanesRepresentable(session: session)
                if session.documents.isEmpty {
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

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(session.documents) { document in
                    EditorTab(document: document, isSelected: document.path == session.selectedPath) {
                        session.select(document.path)
                    } close: {
                        session.closeAsking(document.path, in: NSApp.keyWindow)
                    }
                }
            }
        }
        .frame(height: 30)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) { Color.theme(.separator).frame(height: 1) }
    }
}

struct EditorTab: View {
    let document: EditorDocument
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Text(document.title)
                .font(.system(size: 12))
                .italic(!document.isEditable && document.loadedText != nil)
                .foregroundStyle(Color.theme(isSelected ? .textPrimary : .textSecondary))
                .lineLimit(1)
            Button(action: close) {
                Image(systemName: document.hasUnsavedChanges && !isHovered ? "circle.fill" : "xmark")
                    .font(.system(size: document.hasUnsavedChanges && !isHovered ? 6 : 9, weight: .semibold))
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
        .help(document.path.rawValue)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(document.title + (document.hasUnsavedChanges ? ", изменён" : ""))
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
/// сохраняются при переключении), в иерархии — только выбранная.
struct EditorPanesRepresentable: NSViewRepresentable {
    let session: EditorSession

    func makeNSView(context: Context) -> EditorPanesContainer {
        EditorPanesContainer(session: session)
    }

    func updateNSView(_ nsView: EditorPanesContainer, context: Context) {}
}

@MainActor
final class EditorPanesContainer: NSView {
    private let session: EditorSession
    private var panes: [RepoPath: EditorPane] = [:]
    private weak var shown: EditorPane?

    init(session: EditorSession) {
        self.session = session
        super.init(frame: .zero)
        track()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func track() {
        withObservationTracking {
            sync(documents: session.documents, selected: session.selected)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func sync(documents: [EditorDocument], selected: EditorDocument?) {
        // Закрытые вкладки освобождают свои панели.
        let open = Set(documents.map(\.path))
        for (path, pane) in panes where !open.contains(path) || pane.document !== session.document(for: path) {
            pane.removeFromSuperview()
            panes[path] = nil
        }
        guard let selected else {
            shown?.removeFromSuperview()
            shown = nil
            return
        }
        let pane = panes[selected.path] ?? {
            let pane = EditorPane(document: selected, session: session)
            panes[selected.path] = pane
            return pane
        }()
        guard pane !== shown else { return }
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
        pane.focus()
    }
}
