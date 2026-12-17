import AppKit
import Core
import Observation

/// Навигация по символам окна проекта: Go to Declaration (⌘B, ⌘-щелчок) и Find Usages (⌥F7)
/// поверх `SymbolIndex`. Индекс считает, что и где; здесь — выбор из нескольких кандидатов и
/// использования в попапе у курсора (`SymbolPopup`), открытие места, панель Usages и сообщение
/// «не найдено». Строки списков — с подсветкой синтаксиса.
@MainActor
@Observable
public final class SymbolNavigation {
    public enum Outcome: Equatable, Sendable {
        /// Открыто определение.
        case jumped(SymbolOccurrence)
        /// Показаны использования (число находок).
        case usagesShown(Int)
        /// Выбор отменён или пришёл более поздний запрос.
        case cancelled
        /// Символ не найден; сообщение в `message`.
        case notFound
    }

    /// Результаты для панели Usages.
    @ObservationIgnored public let usages = UsagesModel()
    /// Короткое сообщение для статус-бара («Cannot find declaration…»); гаснет само.
    public private(set) var message: String?

    /// Максимум строк, для которых читается текст в панели Usages.
    static let previewLimit = 500
    static let messageDuration: Duration = .seconds(4)

    @ObservationIgnored private let index: SymbolIndex
    @ObservationIgnored private let open: @MainActor (SymbolOccurrence) -> Void
    @ObservationIgnored private let showUsagesPanel: @MainActor () -> Void
    @ObservationIgnored private let sourceText: @MainActor (RepoPath) async -> String?
    @ObservationIgnored private let popup: @MainActor (SymbolPopupRequest, NSWindow?) async -> SymbolPopupChoice
    @ObservationIgnored private let highlighter: (any SyntaxHighlighting)?
    @ObservationIgnored private let signal: @MainActor () -> Void
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var usagesGeneration = 0
    @ObservationIgnored private var messageTask: Task<Void, Never>?

    public init(
        index: SymbolIndex,
        open: @escaping @MainActor (SymbolOccurrence) -> Void,
        showUsagesPanel: @escaping @MainActor () -> Void,
        sourceText: @escaping @MainActor (RepoPath) async -> String?,
        popup: @escaping @MainActor (SymbolPopupRequest, NSWindow?) async -> SymbolPopupChoice = {
            await SymbolPopup.present($0, in: $1)
        },
        highlighter: (any SyntaxHighlighting)? = DiffViewerController.defaultHighlighter,
        signal: @escaping @MainActor () -> Void = { NSSound.beep() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.index = index
        self.open = open
        self.showUsagesPanel = showUsagesPanel
        self.sourceText = sourceText
        self.popup = popup
        self.highlighter = highlighter
        self.signal = signal
        self.sleep = sleep
    }

    // MARK: - Go to Declaration

    /// ⌘B: перейти к определению символа под `utf16Offset`. Несколько кандидатов — выбор в попапе у
    /// `anchor` (экранная точка). Курсор на определении — вместо перехода использования в попапе.
    @discardableResult
    public func goToDeclaration(
        in path: RepoPath, text: String, utf16Offset: Int, anchor: NSPoint? = nil, window: NSWindow? = nil
    ) async -> Outcome {
        generation += 1
        let current = generation
        guard let lookup = await index.declarations(in: path, text: text, utf16Offset: utf16Offset) else {
            return notFound(String(localized: "No symbol at the cursor", table: "UIWorkspace", comment: "Transient message"))
        }
        guard current == generation else { return .cancelled }
        if lookup.showUsages, let origin = lookup.origin ?? lookup.declarations.first {
            return await popupUsages(of: origin, in: path, text: text, anchor: anchor, window: window, generation: current)
        }
        guard !lookup.declarations.isEmpty else {
            return notFound(String(localized: "Cannot find declaration of ‘\(lookup.word.name)’", table: "UIWorkspace", comment: "Transient message; %@ is a symbol name"))
        }
        guard let target = await pick(
            lookup.declarations, path: path, text: text, anchor: anchor, window: window, generation: current),
            current == generation
        else {
            return .cancelled
        }
        open(target)
        return .jumped(target)
    }

    // MARK: - Find Usages

    /// ⌥F7: использования символа под `utf16Offset` в панель Usages.
    @discardableResult
    public func findUsages(
        in path: RepoPath, text: String, utf16Offset: Int, anchor: NSPoint? = nil, window: NSWindow? = nil
    ) async -> Outcome {
        generation += 1
        let current = generation
        guard let lookup = await index.declarations(in: path, text: text, utf16Offset: utf16Offset) else {
            return notFound(String(localized: "No symbol at the cursor", table: "UIWorkspace", comment: "Transient message"))
        }
        guard current == generation else { return .cancelled }
        let target: SymbolOccurrence
        if let origin = lookup.origin, origin.role == .definition {
            target = origin
        } else if lookup.declarations.isEmpty {
            return notFound(String(localized: "Cannot find declaration of ‘\(lookup.word.name)’", table: "UIWorkspace", comment: "Transient message; %@ is a symbol name"))
        } else if let picked = await pick(
            lookup.declarations, path: path, text: text, anchor: anchor, window: window, generation: current),
            current == generation
        {
            target = picked
        } else {
            return .cancelled
        }
        return await presentUsages(of: target, in: path, text: text, generation: current)
    }

    // MARK: - Внутреннее

    /// Навигация по символу под указателем: диапазон слова (UTF-16) для подчёркивания при ⌘, если
    /// у него есть определение или это само определение; иначе `nil`.
    public func navigableRange(in path: RepoPath, text: String, utf16Offset: Int) async -> Range<Int>? {
        guard let range = SymbolAtPosition.wordRange(in: text, utf16Offset: utf16Offset),
            let lookup = await index.declarations(in: path, text: text, utf16Offset: utf16Offset)
        else { return nil }
        return lookup.showUsages || !lookup.declarations.isEmpty ? range : nil
    }

    private func pick(
        _ candidates: [SymbolOccurrence], path: RepoPath, text: String, anchor: NSPoint?, window: NSWindow?,
        generation current: Int
    ) async -> SymbolOccurrence? {
        if candidates.count == 1 { return candidates[0] }
        let previews = await previewLines(for: candidates, current: path, text: text)
        guard current == generation else { return nil }
        let rows = candidates.map { UsagesModel.Row(occurrence: $0, line: previews[$0] ?? .empty) }
        let request = SymbolPopupRequest(
            mode: .declarations, title: String(localized: "Choose Declaration of \(candidates[0].name)", table: "UIWorkspace", comment: "Popup title; %@ is a symbol name"), rows: rows, anchor: anchor)
        guard case .open(let target) = await popup(request, window) else { return nil }
        return target
    }

    /// ⌘B на определении: использования в попапе у `anchor`; кнопка попапа переносит их в панель Usages.
    private func popupUsages(
        of definition: SymbolOccurrence, in path: RepoPath, text: String, anchor: NSPoint?, window: NSWindow?,
        generation current: Int
    ) async -> Outcome {
        let found = await findUsages(of: definition, in: path, text: text)
        guard current == generation else { return .cancelled }
        guard !found.isEmpty else {
            _ = notFound(String(localized: "No usages of ‘\(definition.name)’ found", table: "UIWorkspace", comment: "Transient message; %@ is a symbol name"))
            return .usagesShown(0)
        }
        let previews = await previewLines(for: found, current: path, text: text)
        guard current == generation else { return .cancelled }
        let rows = found.map { UsagesModel.Row(occurrence: $0, line: previews[$0] ?? .empty) }
        let request = SymbolPopupRequest(
            mode: .usages, title: SymbolPopupRequest.usagesTitle(of: definition), rows: rows, anchor: anchor)
        switch await popup(request, window) {
        case .open(let target):
            open(target)
        case .showInPanel:
            usagesGeneration += 1
            usages.show(definition: definition, usages: found, previews: previews)
            showUsagesPanel()
        case .cancelled:
            break
        }
        return .usagesShown(found.count)
    }

    private func findUsages(of definition: SymbolOccurrence, in path: RepoPath, text: String) async -> [SymbolOccurrence] {
        let local = definition.isLocal || definition.kind == .variable
        let fileText: String? =
            definition.path == path ? text : (local ? await sourceText(definition.path) : nil)
        return await index.usages(of: definition, fileText: fileText)
    }

    /// Строки кода вхождений (первые `previewLimit`) с положением имени и подсветкой. Строки одного
    /// файла подсвечиваются одним вызовом: склеенные через перевод строки.
    func previewLines(
        for items: [SymbolOccurrence], current path: RepoPath, text: String
    ) async -> [SymbolOccurrence: SymbolPreviewLine] {
        var texts: [RepoPath: String] = [path: text]
        var result: [SymbolOccurrence: SymbolPreviewLine] = [:]
        var order: [RepoPath] = []
        for occurrence in items.prefix(Self.previewLimit) {
            if texts[occurrence.path] == nil {
                texts[occurrence.path] = await sourceText(occurrence.path) ?? ""
            }
            if let line = SymbolLinePreview.preview(of: occurrence, in: texts[occurrence.path] ?? "") {
                if !order.contains(occurrence.path) { order.append(occurrence.path) }
                result[occurrence] = line
            }
        }
        guard let highlighter else { return result }
        for file in order {
            let keys = result.keys.filter { $0.path == file }.sorted { ($0.line, $0.column) < ($1.line, $1.column) }
            let lines = keys.map { result[$0]?.text ?? "" }
            let joined = lines.joined(separator: "\n")
            let spans = await Task.detached(priority: .userInitiated) { await highlighter.highlightFragment(joined, path: file) }
                .value
            for (key, spans) in zip(keys, SymbolPreviewHighlight.split(spans, lines: lines)) {
                result[key]?.spans = spans
            }
        }
        return result
    }

    private func presentUsages(
        of definition: SymbolOccurrence, in path: RepoPath, text: String, generation current: Int
    ) async -> Outcome {
        usagesGeneration += 1
        let mine = usagesGeneration
        usages.beginSearch(name: definition.name)
        showUsagesPanel()
        // Вытеснили более поздним вызовом, не показавшим Usages: не оставлять «Searching…».
        func abandon() -> Outcome {
            if mine == usagesGeneration { usages.clear() }
            return .cancelled
        }
        let found = await findUsages(of: definition, in: path, text: text)
        guard current == generation else { return abandon() }
        let previews = await previewLines(for: found, current: path, text: text)
        guard current == generation else { return abandon() }
        usages.show(definition: definition, usages: found, previews: previews)
        return .usagesShown(found.count)
    }

    private func notFound(_ text: String) -> Outcome {
        signal()
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self, sleep] in
            try? await sleep(Self.messageDuration)
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
        return .notFound
    }
}
