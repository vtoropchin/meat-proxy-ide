import Foundation

/// Вид, в котором рисуется схема: светлая или тёмная, и фон под ней (`#RRGGBB`).
public struct DiagramTheme: Hashable, Sendable {
    public let isDark: Bool
    public let background: String

    public init(isDark: Bool, background: String) {
        self.isDark = isDark
        self.background = background
    }
}

/// Нарисованная схема: вектор (PDF) и натуральный размер в пунктах.
public struct DiagramImage: Equatable, Sendable {
    public let pdf: Data
    public let width: Double
    public let height: Double

    public init(pdf: Data, width: Double, height: Double) {
        self.pdf = pdf
        self.width = width
        self.height = height
    }
}

/// Почему схему показать нельзя.
public enum DiagramFailure: Error, Hashable, Sendable {
    /// Сообщение разбора схемы (первая строка).
    case syntax(String)
    case timedOut
    case textTooLong
    case tooManyDiagrams
    case imageTooLarge
    /// Движок рисования недоступен (нет ресурса, не запустился).
    case unavailable
}

/// Порт рисования схем. Реализация — адаптер `Diagrams`, собирается в Main.
@MainActor
public protocol DiagramRendering: AnyObject {
    /// Ошибки — `DiagramFailure` или `CancellationError`.
    func render(_ text: String, theme: DiagramTheme) async throws -> DiagramImage
    /// Освободить тяжёлые ресурсы, если сейчас ничего не рисуется.
    func releaseIfIdle()
}

/// Какие блоки кода — схемы.
public enum DiagramSource {
    public static func isDiagram(languageHint: String?) -> Bool {
        languageHint?.split(whereSeparator: \.isWhitespace).first?.lowercased() == "mermaid"
    }
}

/// Схемы с кэшем и пределами, общие для всех предпросмотров.
@MainActor
public final class DiagramLibrary {
    /// Единиц UTF-16 в тексте одной схемы (так считает и mermaid).
    public static let maxTextLength = 50_000
    /// Схем на документ.
    public static let maxPerDocument = 40

    public typealias Outcome = Result<DiagramImage, DiagramFailure>

    private struct Key: Hashable {
        let text: String
        let theme: DiagramTheme
    }

    private let renderer: any DiagramRendering
    private let entryLimit: Int
    private let byteLimit: Int
    private var entries: [Key: Outcome] = [:]
    /// Порядок использования: давно не нужные — в начале.
    private var order: [Key] = []
    private var bytes = 0
    /// Очередь рисования: ждущий повтор берёт результат из кэша, отменённый не рисуется.
    private var tail: Task<Void, Never>?

    public init(renderer: any DiagramRendering, entryLimit: Int = 64, byteLimit: Int = 16 << 20) {
        self.renderer = renderer
        self.entryLimit = entryLimit
        self.byteLimit = byteLimit
    }

    /// Отказ для блока с этим номером в документе (с нуля); `nil` — можно рисовать.
    public static func rejection(slot: Int) -> DiagramFailure? {
        slot < maxPerDocument ? nil : .tooManyDiagrams
    }

    /// Готовый результат без рисования.
    public func cached(_ text: String, theme: DiagramTheme) -> Outcome? {
        guard text.utf16.count <= Self.maxTextLength else { return .failure(.textTooLong) }
        let key = Key(text: text, theme: theme)
        guard let outcome = entries[key] else { return nil }
        touch(key)
        return outcome
    }

    /// `nil` — рисование отменено.
    public func render(_ text: String, theme: DiagramTheme) async -> Outcome? {
        if let outcome = cached(text, theme: theme) { return outcome }
        let previous = tail
        let work = Task { () -> Outcome? in
            await previous?.value
            guard !Task.isCancelled else { return nil }
            return await self.draw(text, theme: theme)
        }
        tail = Task { _ = await work.value }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func draw(_ text: String, theme: DiagramTheme) async -> Outcome? {
        if let outcome = cached(text, theme: theme) { return outcome }
        do {
            let image = try await renderer.render(text, theme: theme)
            store(.success(image), for: Key(text: text, theme: theme))
            return .success(image)
        } catch let failure as DiagramFailure {
            // Недоступность движка временная: в следующий раз пробуем снова.
            if failure != .unavailable { store(.failure(failure), for: Key(text: text, theme: theme)) }
            return .failure(failure)
        } catch {
            return nil
        }
    }

    public func releaseIfIdle() {
        renderer.releaseIfIdle()
    }

    private func store(_ outcome: Outcome, for key: Key) {
        remove(key)
        entries[key] = outcome
        order.append(key)
        bytes += Self.size(outcome)
        while entries.count > 1, entries.count > entryLimit || bytes > byteLimit, let oldest = order.first {
            remove(oldest)
        }
    }

    private func touch(_ key: Key) {
        guard let index = order.firstIndex(of: key) else { return }
        order.remove(at: index)
        order.append(key)
    }

    private func remove(_ key: Key) {
        guard let outcome = entries.removeValue(forKey: key) else { return }
        bytes -= Self.size(outcome)
        order.removeAll { $0 == key }
    }

    private static func size(_ outcome: Outcome) -> Int {
        if case .success(let image) = outcome { image.pdf.count } else { 0 }
    }
}
