import AppKit
import Core

/// Загрузка диффа во вьюер: читает дифф через порт `DiffReading` вне главного потока,
/// показывает документ или сообщение. Новая загрузка отменяет предыдущую.
@MainActor
public final class DiffViewerController {
    public let view: DiffViewerView
    public private(set) var source: DiffSource?

    /// Что из файла идёт в коммит: после каждой загрузки, ошибки и смены флажков.
    public var onCommitScopeChange: ((DiffSource, DiffCommitScope) -> Void)?

    /// Текущий выбор для коммита.
    public var commitScope: DiffCommitScope {
        guard let source, source.allowsSelection, let document = view.document else { return .none }
        return document.supportsPartialSelection ? .lines(view.selection) : .wholeFile
    }

    /// Выбор для загруженного документа: спрашивается в момент показа, поэтому владелец выбора
    /// (модель коммита) может менять его, пока дифф читается. `nil` — выбраны все изменения, при
    /// перечитывании — прежний выбор вьюера.
    public var selectionForDocument: ((DiffSource, DiffDocument) -> DiffSelection)?

    /// Подсветка синтаксиса обеих сторон; `nil` — текст одним цветом.
    public var highlighter: (any SyntaxHighlighting)?

    /// Подсветка по умолчанию для всех вьюеров: задаёт Main при запуске, чтобы панели,
    /// создающие вьюер сами (коммит, лог), получали её без лишних параметров.
    public static var defaultHighlighter: (any SyntaxHighlighting)?

    private let reader: any DiffReading
    private var loading: Task<Void, Never>?
    private var syntaxTask: Task<Void, Never>?
    /// Номер загрузки: устаревший результат не показывается.
    private var generation = 0

    public init(
        reader: any DiffReading, view: DiffViewerView = DiffViewerView(),
        highlighter: (any SyntaxHighlighting)? = DiffViewerController.defaultHighlighter
    ) {
        self.reader = reader
        self.view = view
        self.highlighter = highlighter
        view.onSelectionChange = { [weak self] _ in
            self?.reportScope()
        }
    }

    /// Показать дифф источника.
    public func show(_ source: DiffSource) {
        let sameSource = self.source == source
        self.source = source
        if !sameSource {
            view.showMessage(String(localized: "Loading…", table: "UIGit", comment: "Diff placeholder while loading"), path: source.path, isLoading: true)
        }
        load(source)
    }

    /// Перечитать текущий источник (например, файл изменился на диске). Выбор переносится
    /// на новый документ по содержимому блоков (`DiffSelection.carried`).
    public func reload() {
        guard let source else { return }
        load(source, keepSelectionIfUnchanged: true)
    }

    /// Ожидание текущей загрузки (для тестов и сценариев, которым нужен готовый документ).
    public func waitUntilLoaded() async {
        await loading?.value
    }

    /// Ожидание подсветки синтаксиса текущего документа (для тестов).
    public func waitUntilHighlighted() async {
        await loading?.value
        await syntaxTask?.value
    }

    private func load(_ source: DiffSource, keepSelectionIfUnchanged: Bool = false) {
        loading?.cancel()
        generation += 1
        let current = generation
        let reader = self.reader
        loading = Task { [weak self] in
            let result: Result<DiffLoadResult, any Error>
            do {
                result = .success(try await DiffLoader.load(source, using: reader))
            } catch {
                result = .failure(error)
            }
            guard let self, self.generation == current, !Task.isCancelled else { return }
            self.present(result, source: source, keepSelectionIfUnchanged: keepSelectionIfUnchanged)
        }
    }

    private func present(
        _ result: Result<DiffLoadResult, any Error>, source: DiffSource, keepSelectionIfUnchanged: Bool
    ) {
        switch result {
        case .success(.document(let document)):
            let selection = source.allowsSelection ? selectionForDocument?(source, document) : nil
            if keepSelectionIfUnchanged, let old = view.document {
                if old == document { return }
                let carried = old.path == document.path && old.supportsPartialSelection
                    ? view.selection.carried(from: old, to: document) : nil
                view.show(document, selectionEnabled: source.allowsSelection, selection: selection ?? carried)
            } else {
                view.show(document, selectionEnabled: source.allowsSelection, selection: selection)
            }
            highlightSyntax(of: document)
        case .success(.identical):
            view.discardPendingEntry()
            view.showMessage(String(localized: "Contents are identical", table: "UIGit", comment: "Diff placeholder"), path: source.path)
        case .failure(is CancellationError):
            return
        case .failure(let error as GitError):
            view.discardPendingEntry()
            view.showMessage(error.message.isEmpty ? String(localized: "Cannot load diff", table: "UIGit", comment: "Diff placeholder on error") : error.message, path: source.path)
        case .failure(let error):
            view.discardPendingEntry()
            view.showMessage(String(localized: "Cannot load diff: \(String(describing: error))", table: "UIGit", comment: "Diff placeholder on error; argument is the error"), path: source.path)
        }
        reportScope()
    }

    /// Раскраска приходит после показа документа: дифф виден сразу, цвет — когда готов.
    /// Перечитывание того же содержимого её не отменяет: вью примет результат, только если
    /// показывает тот же документ.
    private func highlightSyntax(of document: DiffDocument) {
        syntaxTask?.cancel()
        guard let highlighter, !document.diff.isBinary else { return }
        syntaxTask = Task { [weak self] in
            let highlights = await DiffSyntax.highlight(document, using: highlighter)
            guard let self, !Task.isCancelled else { return }
            self.view.showSyntax(highlights, for: document)
        }
    }

    private func reportScope() {
        guard let source else { return }
        onCommitScopeChange?(source, commitScope)
    }
}
