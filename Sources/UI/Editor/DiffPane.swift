import AppKit
import Core

/// Панель preview-вкладки диффа: встроенный `DiffViewerController`, один для всех источников
/// (`DiffTab.source`). F7/⇧F7 обрабатывает вьюер; ⌘W закрывает выбранную вкладку окна проекта
/// (`MainWindowController.closeSelectedTab`), фокус не важен.
///
/// Локальные изменения — с флажками блоков: это тот же выбор, что у списка панели коммита
/// (`CommitWorkflow.inclusion`), в обе стороны. Дифф перечитывается вслед за репозиторием.
@MainActor
final class DiffPane: NSView {
    let viewer: DiffViewerController
    private let workflow: CommitWorkflow?
    /// `Repository.revision`, при которой прочитаны показанные локальные изменения; `nil` — показано другое.
    private var shownRevision: Int?

    init(reader: any DiffReading, sourceJump: DiffSourceJumpAction? = nil, workflow: CommitWorkflow? = nil) {
        viewer = DiffViewerController(reader: reader)
        self.workflow = workflow
        super.init(frame: .zero)
        viewer.view.sourceJump = sourceJump
        viewer.selectionForDocument = { [weak workflow] source, document in
            workflow?.inclusion.selection(for: source.path, in: document) ?? .all(in: document)
        }
        viewer.onCommitScopeChange = { [weak self] source, scope in self?.scopeChanged(source, scope) }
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

    /// Показать дифф вкладки. Тот же дифф не перечитывается, кроме локальных изменений после
    /// обновления репозитория. Вызывается под наблюдением: чтения модели здесь — подписка на неё.
    func show(_ tab: DiffTab, navigation: DiffFileNavigation? = nil) {
        viewer.view.fileNavigation = navigation
        let source = tab.source(in: workflow?.repository.status)
        guard tab.content == .localChanges, let workflow else {
            shownRevision = nil
            if viewer.source != source { viewer.show(source) }
            return
        }
        let previous = shownRevision
        shownRevision = workflow.repository.revision
        // Читается до выхода ниже: подписка на выбор нужна и пока дифф загружается.
        let inclusion = workflow.inclusion
        guard viewer.source == source else {
            viewer.show(source)
            return
        }
        applySelection(of: tab.path, from: inclusion)
        if previous != shownRevision { viewer.reload() }
    }

    /// Выбор изменился в модели (флажок файла в списке, коммит): флажки блоков повторяют его.
    private func applySelection(of path: RepoPath, from inclusion: CommitInclusion) {
        guard let document = viewer.view.document, document.supportsPartialSelection else { return }
        let selection = inclusion.selection(for: path, in: document)
        if viewer.view.selection != selection { viewer.view.selection = selection }
    }

    /// Выбор в модели меняет только действие пользователя: после загрузки вьюер показывает её же
    /// выбор, и модель лишь переводит его на новый документ.
    private func scopeChanged(_ source: DiffSource, _ scope: DiffCommitScope) {
        guard let workflow, let document = viewer.view.document, case .lines(let selection) = scope
        else { return }
        if selection == workflow.inclusion.selection(for: source.path, in: document) {
            workflow.diffReloaded(document, for: source.path)
            return
        }
        workflow.applyDiffSelection(scope, document: document, for: source.path)
    }
}
