import Core
import Foundation

/// Порты `Workspace` поверх git CLI: поиск корня репозитория и клонирование.
///
/// Намеренно автономны и малы: общую обёртку над git CLI ведёт задача «Ядро»; при её
/// появлении эти адаптеры переводятся на неё без изменения портов Core.
public struct GitRepositoryLocator: RepositoryLocator {
    public let executableURL: URL

    public init(executableURL: URL = GitCLI.defaultExecutableURL) {
        self.executableURL = executableURL
    }

    public func repositoryRoot(containing path: String) async -> ProjectLocation? {
        let result = await GitProcess.run(
            executableURL, arguments: ["-C", path, "rev-parse", "--show-toplevel"]
        )
        guard result.status == 0 else { return nil }
        let root = String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return root.isEmpty ? nil : ProjectLocation(path: root)
    }
}

public struct GitRepositoryCloner: RepositoryCloner {
    public let executableURL: URL

    public init(executableURL: URL = GitCLI.defaultExecutableURL) {
        self.executableURL = executableURL
    }

    public func clone(remoteURL: String, into destination: ProjectLocation) async throws(CloneFailure) {
        // `--` отделяет адрес от опций: адрес вида `-u...` не станет флагом git.
        let result = await GitProcess.run(
            executableURL, arguments: ["clone", "--", remoteURL, destination.path]
        )
        guard result.status == 0 else {
            let stderr = String(decoding: result.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw CloneFailure(message: stderr.isEmpty ? "git clone exited with status \(result.status)" : stderr)
        }
    }
}

/// Запуск git без терминала: не ждёт ввода пароля, читает оба потока параллельно.
enum GitProcess {
    struct Result: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static func run(_ executableURL: URL, arguments: [String]) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runBlocking(executableURL, arguments: arguments))
            }
        }
    }

    private static func runBlocking(_ executableURL: URL, arguments: [String]) -> Result {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        // Без терминала git не должен спрашивать логин/пароль и висеть.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
        } catch {
            return Result(status: -1, stdout: Data(), stderr: Data("\(error.localizedDescription)".utf8))
        }
        // stderr читается в другом потоке: заполненный буфер одного канала не блокирует другой.
        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, stdout: stdout, stderr: errBox.data)
    }

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }
}
