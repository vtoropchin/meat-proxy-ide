import AppKit
import Core
import Observation

/// Навигация по символам окна проекта: Go to Declaration (⌘B, ⌘-щелчок) и Find Usages (⌥F7)
/// поверх `SymbolIndex`. Индекс считает, что и где; здесь — выбор из нескольких кандидатов,
/// открытие места, панель Usages и сообщение «не найдено».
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
    @ObservationIgnored private let chooser: @MainActor ([SymbolOccurrence], NSPoint?) async -> SymbolOccurrence?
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
        chooser: @escaping @MainActor ([SymbolOccurrence], NSPoint?) async -> SymbolOccurrence? = {
            SymbolChooser.choose($0, at: $1)
        },
        signal: @escaping @MainActor () -> Void = { NSSound.beep() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.index = index
        self.open = open
        self.showUsagesPanel = showUsagesPanel
        self.sourceText = sourceText
        self.chooser = chooser
        self.signal = signal
        self.sleep = sleep
    }

    // MARK: - Go to Declaration

    /// ⌘B: перейти к определению символа под `utf16Offset`. Несколько кандидатов — выбор в меню у
    /// `anchor` (экранная точка). Курсор на определении — вместо перехода показываются использования.
    @discardableResult
    public func goToDeclaration(
        in path: RepoPath, text: String, utf16Offset: Int, anchor: NSPoint? = nil
    ) async -> Outcome {
        generation += 1
        let current = generation
        guard let lookup = await index.declarations(in: path, text: text, utf16Offset: utf16Offset) else {
            return notFound("No symbol at the cursor")
        }
        guard current == generation else { return .cancelled }
        if lookup.showUsages, let origin = lookup.origin ?? lookup.declarations.first {
            return await presentUsages(of: origin, in: path, text: text, generation: current)
        }
        guard !lookup.declarations.isEmpty else {
            return notFound("Cannot find declaration of ‘\(lookup.word.name)’")
        }
        guard let target = await pick(lookup.declarations, anchor: anchor), current == generation else {
            return .cancelled
        }
        open(target)
        return .jumped(target)
    }

    // MARK: - Find Usages

    /// ⌥F7: использования символа под `utf16Offset` в панель Usages.
    @discardableResult
    public func findUsages(in path: RepoPath, text: String, utf16Offset: Int, anchor: NSPoint? = nil) async -> Outcome {
        generation += 1
        let current = generation
        guard let lookup = await index.declarations(in: path, text: text, utf16Offset: utf16Offset) else {
            return notFound("No symbol at the cursor")
        }
        guard current == generation else { return .cancelled }
        let target: SymbolOccurrence
        if let origin = lookup.origin, origin.role == .definition {
            target = origin
        } else if lookup.declarations.isEmpty {
            return notFound("Cannot find declaration of ‘\(lookup.word.name)’")
        } else if let picked = await pick(lookup.declarations, anchor: anchor), current == generation {
            target = picked
        } else {
            return .cancelled
        }
        return await presentUsages(of: target, in: path, text: text, generation: current)
    }

    // MARK: - Внутреннее

    private func pick(_ candidates: [SymbolOccurrence], anchor: NSPoint?) async -> SymbolOccurrence? {
        if candidates.count == 1 { return candidates[0] }
        return await chooser(candidates, anchor)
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
        let local = definition.isLocal || definition.kind == .variable
        let fileText: String? =
            definition.path == path ? text : (local ? await sourceText(definition.path) : nil)
        let found = await index.usages(of: definition, fileText: fileText)
        guard current == generation else { return abandon() }
        var texts: [RepoPath: String] = [path: text]
        var previews: [SymbolOccurrence: String] = [:]
        for occurrence in found.prefix(Self.previewLimit) {
            if texts[occurrence.path] == nil {
                texts[occurrence.path] = await sourceText(occurrence.path) ?? ""
            }
            if let line = SymbolLinePreview.line(occurrence.line, in: texts[occurrence.path] ?? "") {
                previews[occurrence] = line
            }
        }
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
