import Core
import Foundation

/// Адаптер git CLI. Наружный круг: знает про процессы и файловую систему,
/// реализует порты Core (появятся в задаче «Ядро»). Сейчас — только точка входа в git.
public struct GitCLI: Sendable {
    public let executableURL: URL

    public init(executableURL: URL = GitCLI.defaultExecutableURL) {
        self.executableURL = executableURL
    }

    /// git из Command Line Tools / Xcode; есть на любой машине разработчика macOS.
    public static let defaultExecutableURL = URL(fileURLWithPath: "/usr/bin/git")
}
