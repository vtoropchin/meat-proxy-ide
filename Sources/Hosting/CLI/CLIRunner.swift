import Foundation

/// Запуск короткой команды CLI (gh, glab) с чтением stdout, тайм-аутом и отменой.
///
/// Вывод stderr не читается в результат и никуда не пишется: в нём может быть служебная
/// информация об аккаунте. Окружение — из `environment` (Main передаёт окружение
/// login-оболочки), исполняемый файл ищется в его PATH и в стандартных каталогах Homebrew.
public struct CLIRunner: Sendable {
    public struct Output: Sendable {
        public var exitCode: Int32
        public var stdout: Data
    }

    public enum Failure: Error, Equatable {
        case executableNotFound(String)
        case launchFailed
        case timedOut
    }

    private let environment: @Sendable () async -> [String: String]
    private let extraSearchPaths: [String]
    public var timeout: Duration

    /// - Parameters:
    ///   - environment: окружение процесса; PATH из него определяет поиск исполняемых файлов.
    ///   - extraSearchPaths: каталоги после PATH (gh/glab из Homebrew при урезанном PATH launchd).
    public init(
        environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
        extraSearchPaths: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
        timeout: Duration = .seconds(15)
    ) {
        self.environment = environment
        self.extraSearchPaths = extraSearchPaths
        self.timeout = timeout
    }

    /// - Parameter removing: переменные, которые убираются из окружения процесса.
    public func run(
        _ executableName: String, _ arguments: [String], extraEnvironment: [String: String] = [:],
        removing: [String] = []
    ) async throws -> Output {
        try Task.checkCancellation()
        var environment = await environment()
        environment.merge(extraEnvironment) { _, new in new }
        for name in removing { environment[name] = nil }
        guard let executable = Self.locate(executableName, path: environment["PATH"], extra: extraSearchPaths) else {
            throw Failure.executableNotFound(executableName)
        }
        let process = ProcessBox(executable: executable, arguments: arguments, environment: environment)
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Output?.self) { group in
                group.addTask { try await process.run() }
                group.addTask { [timeout] in
                    try await Task.sleep(for: timeout)
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let output = first else {
                    process.terminate()
                    throw Failure.timedOut
                }
                return output
            }
        } onCancel: {
            process.terminate()
        }
    }

    /// Первый исполняемый файл с именем `name` в каталогах PATH, затем в `extra`.
    static func locate(_ name: String, path: String?, extra: [String]) -> URL? {
        let directories = (path ?? "").split(separator: ":").map(String.init) + extra
        let fileManager = FileManager.default
        for directory in directories where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

/// Процесс и его вывод; terminate безопасен из любого потока.
private final class ProcessBox: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()

    init(executable: URL, arguments: [String], environment: [String: String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    func run() async throws -> CLIRunner.Output {
        let pipe = Pipe()
        process.standardOutput = pipe
        let exited = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { process in
            exited.continuation.yield(process.terminationStatus)
            exited.continuation.finish()
        }
        do {
            try lock.withLock { try process.run() }
        } catch {
            throw CLIRunner.Failure.launchFailed
        }
        // Пишущий конец остаётся только у процесса: EOF наступит с его выходом.
        try? pipe.fileHandleForWriting.close()
        // Пайп читается параллельно ожиданию, чтобы процесс не встал на заполненном буфере.
        let reader = Task.detached { (try? pipe.fileHandleForReading.readToEnd()) ?? Data() }
        var exitCode: Int32 = -1
        for await code in exited.stream { exitCode = code }
        try Task.checkCancellation()
        return CLIRunner.Output(exitCode: exitCode, stdout: await reader.value)
    }

    func terminate() {
        lock.withLock {
            if process.isRunning { process.terminate() }
        }
    }
}
