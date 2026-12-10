import Foundation

/// Процесс, чей stdout читается построчно по мере вывода (поиск по файлам).
///
/// Строки приходят пачками — по одной на прочитанный из пайпа кусок, без перевода строки.
/// Последнее событие — `exit` с кодом выхода и (обрезанным) stderr. Прекращение чтения
/// потока останавливает процесс: SIGTERM, через 2 с — SIGKILL.
enum LineStreamProcess {
    enum Event: Sendable {
        case lines([[UInt8]])
        case exit(code: Int32, stderr: [UInt8])
    }

    /// Сколько stderr хранить: сообщение об ошибке, не журнал.
    static let stderrLimit = 64 * 1024

    static func run(
        executable: URL, arguments: [String], directory: URL, environment: [String: String]
    ) -> AsyncThrowingStream<Event, any Error> {
        AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = environment
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            process.standardInput = FileHandle.nullDevice

            let done = DispatchGroup()
            let stderr = LockedBytes()
            done.enter()
            process.terminationHandler = { _ in done.leave() }

            let cancelled = LockedFlag()
            continuation.onTermination = { termination in
                guard case .cancelled = termination else { return }
                cancelled.set()
                terminate(process)
            }

            do {
                try process.run()
            } catch {
                continuation.finish(throwing: ProcessRunner.Failure.launchFailed(error.localizedDescription))
                return
            }
            // Чтение прекратили до запуска: onTermination не застал процесс работающим.
            if cancelled.isSet { terminate(process) }
            // Предок держит копии пишущих концов: без закрытия EOF не наступит.
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()

            done.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                drainLines(outPipe.fileHandleForReading) { continuation.yield(.lines($0)) }
                done.leave()
            }
            done.enter()
            DispatchQueue.global(qos: .utility).async {
                // Свой autorelease-пул на порцию: см. `ProcessRunner.drain`.
                while autoreleasepool(invoking: {
                    let chunk = errPipe.fileHandleForReading.availableData
                    if chunk.isEmpty { return false }
                    stderr.append(chunk, limit: stderrLimit)
                    return true
                }) {}
                done.leave()
            }
            done.notify(queue: .global()) {
                continuation.yield(.exit(code: process.terminationStatus, stderr: stderr.value))
                continuation.finish()
            }
        }
    }

    /// Читать до EOF, отдавая каждую порцию целых строк; хвост без `\n` — в конце.
    private static func drainLines(_ handle: FileHandle, _ emit: ([[UInt8]]) -> Void) {
        var pending: [UInt8] = []
        // Свой autorelease-пул на порцию: см. `ProcessRunner.drain`.
        while autoreleasepool(invoking: { () -> Bool in
            let chunk = handle.availableData
            if chunk.isEmpty { return false }
            // Перевод строки ищется только в новом куске: длинная строка без `\n` (минифицированный
            // файл) не пересматривается целиком на каждом чтении.
            let offset = pending.count
            pending.append(contentsOf: chunk)
            guard let newlineInChunk = chunk.lastIndex(of: 0x0A) else { return true }
            let lastNewline = offset + (newlineInChunk - chunk.startIndex)
            let lines = pending[..<lastNewline].split(separator: 0x0A, omittingEmptySubsequences: false)
            pending.removeSubrange(...lastNewline)
            // Небольшие пачки: потребитель отвечает на отмену между ними, а не после разбора
            // всего вывода (git grep отдаёт вывод файла целиком).
            for start in stride(from: 0, to: lines.count, by: batchLimit) {
                emit(lines[start..<min(start + batchLimit, lines.count)].map(Array.init))
            }
            return true
        }) {}
        if !pending.isEmpty { emit([pending]) }
    }

    /// Строк в одном событии `lines`.
    static let batchLimit = 256

    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// Байты под замком (stderr читается в фоне).
private final class LockedBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []

    func append(_ data: Data, limit: Int) {
        lock.withLock {
            let room = limit - bytes.count
            if room > 0 { bytes.append(contentsOf: data.prefix(room)) }
        }
    }

    var value: [UInt8] { lock.withLock { bytes } }
}

/// Флаг под замком.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() { lock.withLock { flag = true } }
    var isSet: Bool { lock.withLock { flag } }
}
