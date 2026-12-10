/// Идентичность продукта: имя и версия, которые показывает приложение.
///
/// Core — внутренний круг: здесь только модель и правила, без AppKit, SwiftUI и git.
public struct ProductInfo: Equatable, Sendable {
    public let name: String
    public let version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }

    /// Заголовок, под которым приложение показывает себя пользователю.
    public var displayTitle: String { "\(name) \(version)" }
}
