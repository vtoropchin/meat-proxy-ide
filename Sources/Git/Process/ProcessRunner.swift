import Foundation

/// Результат завершённого процесса.
struct ProcessOutput: Sendable {
    var exitCode: Int32
    var stdout: [UInt8]
    var stderr: [UInt8]
}

/// Запуск внешнего процесса с полным чтением stdout/stderr и отменой.
///
/// Отмена задачи Swift посылает процессу SIGTERM (через 2 с — SIGKILL) и бросает
/// `CancellationError`; команда, успевшая завершиться успешно, возвращает результат.
/// Потомки (фоновые задачи хуков, ssh), держащие пайпы после выхода процесса, не задерживают
/// возврат: после выхода EOF ждём не дольше `pipeDrainGrace`, после отмены — не ждём.
struct ProcessRunner: Sendable {
    enum Failure: Error {
        case launchFailed(String)
    }

    /// Сколько ждать EOF пайпов после выхода процесса.
    static let pipeDrainGrace: DispatchTimeInterval = .milliseconds(500)

    func run(
        executable: URL, arguments: [String], currentDirectory: URL?,
        environment: [String: String], stdin: [UInt8]? = nil
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()
        let execution = Execution()
        let output = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, Error>) in
                execution.start(
                    executable: executable, arguments: arguments, currentDirectory: currentDirectory,
                    environment: environment, stdin: stdin, continuation: continuation)
            }
        } onCancel: {
            execution.cancel()
        }
        if execution.wasCancelled && output.exitCode != 0 {
            throw CancellationError()
        }
        return output
    }
}

/// Состояние одного запуска; все поля под замком.
private final class Execution: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var terminated = false
    private var stdoutDone = false
    private var stderrDone = false
    private var drainExpired = false
    private var stdout: [UInt8] = []
    private var stderr: [UInt8] = []
    private var exitCode: Int32 = 0
    private var continuation: CheckedContinuation<ProcessOutput, Error>?

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func start(
        executable: URL, arguments: [String], currentDirectory: URL?,
        environment: [String: String], stdin: [UInt8]?,
        continuation: CheckedContinuation<ProcessOutput, Error>
    ) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe ?? FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            self?.finishProcess(exitCode: process.terminationStatus)
        }

        let alreadyCancelled: Bool = lock.withLock {
            self.continuation = continuation
            self.process = process
            return cancelled
        }
        if alreadyCancelled {
            resume(with: .failure(CancellationError()))
            return
        }

        do {
            try process.run()
        } catch {
            resume(with: .failure(ProcessRunner.Failure.launchFailed(error.localizedDescription)))
            return
        }

        // Пайпы читаются в фоне порциями, чтобы процесс не встал на заполненном буфере,
        // а прочитанное было доступно, даже если EOF не наступит.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            drain(outPipe.fileHandleForReading, stdout: true)
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            drain(errPipe.fileHandleForReading, stdout: false)
        }
        if let inPipe, let stdin {
            let handle = inPipe.fileHandleForWriting
            // Процесс может выйти, не дочитав stdin: запись должна дать EPIPE, а не SIGPIPE,
            // который завершил бы приложение.
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                try? handle.write(contentsOf: Data(stdin))
                try? handle.close()
            }
        }
        // Предок держит копии пишущих концов пайпов — закрываем, иначе EOF не наступит.
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        // Отмена пришла между проверкой выше и запуском: процесс не был ещё запущен.
        if wasCancelled { cancel() }
    }

    func cancel() {
        let process: Process? = lock.withLock {
            cancelled = true
            return self.process
        }
        guard let process, process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
        // Если процесс уже завершился, а потомки держат пайпы, возвращаемся сразу.
        resumeIfReady()
    }

    private func finishProcess(exitCode: Int32) {
        lock.withLock {
            terminated = true
            self.exitCode = exitCode
        }
        resumeIfReady()
        DispatchQueue.global().asyncAfter(deadline: .now() + ProcessRunner.pipeDrainGrace) { [self] in
            lock.withLock { drainExpired = true }
            resumeIfReady()
        }
    }

    private func drain(_ handle: FileHandle, stdout isStdout: Bool) {
        // availableData отдаёт autorelease-объект, а у потока GCD пул освобождается только по
        // окончании блока: без своего пула все порции вывода (буферы много больше прочитанного)
        // живут до конца процесса — 6 МБ вывода `git log` стоили ~150 МБ памяти.
        while true {
            let more: Bool = autoreleasepool {
                let chunk = handle.availableData
                if chunk.isEmpty { return false }
                lock.withLock {
                    if isStdout { stdout += chunk } else { stderr += chunk }
                }
                return true
            }
            if !more { break }
        }
        lock.withLock {
            if isStdout { stdoutDone = true } else { stderrDone = true }
        }
        resumeIfReady()
    }

    private func resumeIfReady() {
        let output: ProcessOutput? = lock.withLock {
            guard terminated, (stdoutDone && stderrDone) || cancelled || drainExpired else { return nil }
            return ProcessOutput(exitCode: exitCode, stdout: stdout, stderr: stderr)
        }
        if let output { resume(with: .success(output)) }
    }

    private func resume(with result: Result<ProcessOutput, Error>) {
        let continuation: CheckedContinuation<ProcessOutput, Error>? = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }
}
