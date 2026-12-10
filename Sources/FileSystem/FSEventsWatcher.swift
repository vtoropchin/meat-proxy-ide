import Core
import CoreServices
import Foundation

/// Наблюдение за деревом каталогов через FSEvents (порт `FileSystemWatching`).
///
/// События уровня файлов (`kFSEventStreamCreateFlagFileEvents`); `latency` — задержка
/// доставки, за которую FSEvents склеивает частые изменения в одну пачку. Собственные
/// записи процесса не исключаются (`IgnoreSelf` не задан): приложение само сохраняет
/// открытые файлы, и сверка по содержимому идёт в `OpenFilesMonitor`.
public struct FSEventsWatcher: FileSystemWatching {
    public var latency: Duration

    public init(latency: Duration = .milliseconds(100)) {
        self.latency = latency
    }

    public func events(under paths: [String]) -> AsyncStream<[FileSystemEvent]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [FileSystemEvent].self, bufferingPolicy: .unbounded)
        guard !paths.isEmpty, let handle = EventStream.start(paths: paths, latency: latency, continuation: continuation)
        else {
            continuation.finish()
            return stream
        }
        continuation.onTermination = { _ in handle.stop() }
        return stream
    }
}

/// Владелец FSEventStream: создание, запуск и однократная остановка.
private final class EventStream: Sendable {
    private let queue: DispatchQueue
    nonisolated(unsafe) private let stream: FSEventStreamRef

    private init(stream: FSEventStreamRef, queue: DispatchQueue) {
        self.stream = stream
        self.queue = queue
    }

    static func start(
        paths: [String], latency: Duration, continuation: AsyncStream<[FileSystemEvent]>.Continuation
    ) -> EventStream? {
        let box = Unmanaged.passRetained(ContinuationBox(continuation))
        var context = FSEventStreamContext(
            version: 0, info: box.toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<ContinuationBox>.fromOpaque(info).retain()
                return UnsafeRawPointer(info)
            },
            release: { info in
                guard let info else { return }
                Unmanaged<ContinuationBox>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        let seconds = Double(latency.components.seconds) + Double(latency.components.attoseconds) / 1e18
        let created = FSEventStreamCreate(
            kCFAllocatorDefault, eventCallback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), seconds, flags)
        // Контекст удерживает коробку сам (retain-колбэк); начальная ссылка больше не нужна.
        box.release()
        guard let created else { return nil }
        let queue = DispatchQueue(label: "MeatProxyIDE.FSEvents", qos: .userInitiated)
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        return EventStream(stream: created, queue: queue)
    }

    /// Остановка на очереди событий: FSEventStreamStop ждёт текущий колбэк, поэтому не
    /// блокирует вызывающий поток (часто главный). Вызывается один раз — из onTermination.
    func stop() {
        nonisolated(unsafe) let stream = self.stream
        queue.async {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

private final class ContinuationBox: @unchecked Sendable {
    let continuation: AsyncStream<[FileSystemEvent]>.Continuation

    init(_ continuation: AsyncStream<[FileSystemEvent]>.Continuation) {
        self.continuation = continuation
    }
}

/// Колбэк FSEvents: пути и флаги → события порта; доставка сразу, без перехода между
/// акторами, чтобы порядок пачек сохранялся.
private func eventCallback(
    stream: ConstFSEventStreamRef, info: UnsafeMutableRawPointer?, count: Int, paths: UnsafeMutableRawPointer,
    flags: UnsafePointer<FSEventStreamEventFlags>, ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let box = Unmanaged<ContinuationBox>.fromOpaque(info).takeUnretainedValue()
    let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
    var events: [FileSystemEvent] = []
    events.reserveCapacity(count)
    for index in 0 ..< count {
        guard let path = array[index] as? String else { continue }
        events.append(FileSystemEventMapping.event(path: path, flags: flags[index]))
    }
    if !events.isEmpty { box.continuation.yield(events) }
}

/// Перевод флагов FSEvents в событие порта (отдельно — для тестов).
enum FileSystemEventMapping {
    static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
            | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)

    static func event(path: String, flags: FSEventStreamEventFlags) -> FileSystemEvent {
        FileSystemEvent(
            path: path,
            isDirectory: flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0,
            requiresRescan: flags & rescanFlags != 0)
    }
}
