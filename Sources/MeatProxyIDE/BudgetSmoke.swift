import AppKit
import Core
import Darwin
import Foundation
import UI

/// Смоук-замер бюджета ресурсов (scripts/measure-budget.sh, методика — docs/budget.md).
///
/// Включается переменной окружения `MEATPROXY_SMOKE_PROJECT`; без неё приложение работает как
/// обычно. Сценарий без участия пользователя: окно восстановленного проекта → 5 файлов
/// в редакторе → дифф рабочего дерева → Git log (терминал создан раскладкой по умолчанию) →
/// выдержка с замером памяти → строка `BUDGET_SMOKE {json}` в stdout → выход.
///
/// Переменные: `MEATPROXY_SMOKE_PROJECT` — корень репозитория (как его вернёт git);
/// `MEATPROXY_SMOKE_FILES` — пути файлов от корня через `:`; `MEATPROXY_SMOKE_DIFF` — файл для
/// диффа рабочего дерева; `MEATPROXY_SMOKE_SETTLE` — выдержка после сценария, с (8);
/// `MEATPROXY_SMOKE_HOLD` — пауза перед выходом для внешних замеров (footprint, vmmap,
/// leaks), с (0); `MEATPROXY_SMOKE_SKIP_LOG=1` — не открывать Git log (замер этапов по отдельности).
@MainActor
final class BudgetSmoke {
    struct Configuration {
        var project: String
        var files: [RepoPath]
        var diffFile: RepoPath?
        var settle: Double
        var hold: Double
        var showsLog: Bool

        init?(environment: [String: String]) {
            guard let project = environment["MEATPROXY_SMOKE_PROJECT"], !project.isEmpty else { return nil }
            self.project = project
            files = (environment["MEATPROXY_SMOKE_FILES"] ?? "").split(separator: ":").map { RepoPath(String($0)) }
            diffFile = environment["MEATPROXY_SMOKE_DIFF"].flatMap { $0.isEmpty ? nil : RepoPath($0) }
            settle = environment["MEATPROXY_SMOKE_SETTLE"].flatMap(Double.init) ?? 8
            hold = environment["MEATPROXY_SMOKE_HOLD"].flatMap(Double.init) ?? 0
            showsLog = environment["MEATPROXY_SMOKE_SKIP_LOG"] != "1"
        }
    }

    private let configuration: Configuration
    private var marks: [(String, Double)] = []
    /// Время «окно интерактивно» по часам системы (мс Unix): скрипт считает от команды запуска.
    private var interactiveUnixMilliseconds: Double?
    private var memory: [(String, MemorySample)] = []
    private var peak = MemorySample(footprint: 0, resident: 0)
    /// Footprint во время выдержки: [мс от exec, МБ].
    private var timeline: [[Double]] = []
    private var started = false
    private var diffWindow: NSWindow?
    private var diffViewer: DiffViewerController?

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    /// Начало `applicationDidFinishLaunching`.
    func didFinishLaunching() {
        mark("didFinishLaunching")
    }

    /// Окно проекта показано: дождаться первой отрисовки и запустить сценарий.
    func projectWindowShown(_ controller: MainWindowController) {
        guard !started, controller.project.path == configuration.project else { return }
        started = true
        mark("windowShown")
        // Наблюдатель «перед ожиданием» после фиксации Core Animation (порядок 2 000 000):
        // окно отрисовано и главный поток свободен — окно интерактивно.
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_100_000
        ) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.mark("interactive")
                self.interactiveUnixMilliseconds = (Date().timeIntervalSince1970 * 1000).rounded()
                self.sample("interactive")
                Task { await self.runScenario(controller) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func runScenario(_ controller: MainWindowController) async {
        let context = controller.context
        for path in configuration.files {
            await context.editor.open(path)
            // Выбранная вкладка подсвечивается своим вью: даём ей время до следующего файла.
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(100))
                updatePeak()
            }
        }
        mark("filesOpened")
        sample("filesOpened")

        if let diffFile = configuration.diffFile {
            let viewer = DiffViewerController(reader: context.repository.reader)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.contentView = viewer.view
            window.title = "Diff: \(diffFile.rawValue)"
            viewer.show(.workingTree(diffFile))
            window.orderFront(nil)
            await viewer.waitUntilHighlighted()
            diffViewer = viewer
            diffWindow = window
            controller.window?.makeKeyAndOrderFront(nil)
            mark("diffShown")
            sample("diffShown")
        }

        // Терминал создан раскладкой по умолчанию (нижняя зона); лог — вторая панель той же зоны,
        // оба вью живут до закрытия окна.
        controller.showPanel(.terminal)
        if configuration.showsLog { controller.showPanel(.gitLog) }
        mark("panelsShown")

        let deadline = ContinuousClock.now + .seconds(configuration.settle)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            updatePeak()
        }
        sample("settled")
        report()

        if configuration.hold > 0 {
            try? await Task.sleep(for: .seconds(configuration.hold))
            sample("held")
            report()
        }
        diffWindow?.close()
        NSApp.terminate(nil)
    }

    // MARK: Замеры

    private func mark(_ name: String) {
        marks.append((name, Self.millisecondsSinceExec()))
    }

    private func sample(_ name: String) {
        let current = MemorySample.current()
        memory.append((name, current))
        peak = peak.max(current)
    }

    private func updatePeak() {
        let current = MemorySample.current()
        peak = peak.max(current)
        timeline.append([(Self.millisecondsSinceExec()).rounded(), current.megabytes["footprint"] ?? 0])
    }

    private func report() {
        var timings: [String: Double] = [:]
        for (name, value) in marks { timings[name] = (value * 10).rounded() / 10 }
        var samples: [String: [String: Double]] = [:]
        for (name, value) in memory { samples[name] = value.megabytes }
        let object: [String: Any] = [
            "pid": Int(getpid()),
            "timings_ms": timings,
            "memory_mb": samples,
            "peak_mb": peak.megabytes,
            "footprint_timeline": timeline,
            "interactive_unix_ms": interactiveUnixMilliseconds ?? 0,
            // Кэш освобождённых крупных блоков malloc выключает LSEnvironment в Info.plist.
            "malloc_large_cache": ProcessInfo.processInfo.environment["MallocLargeCache"] ?? "default",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            let line = String(data: data, encoding: .utf8)
        else { return }
        print("BUDGET_SMOKE \(line)")
        fflush(stdout)
    }

    /// Миллисекунды от exec процесса (время старта из ядра, `KERN_PROC_PID`).
    static func millisecondsSinceExec() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return -1 }
        let start = info.kp_proc.p_un.__p_starttime
        var now = timeval()
        gettimeofday(&now, nil)
        let seconds = Double(now.tv_sec - start.tv_sec) + Double(Int(now.tv_usec) - Int(start.tv_usec)) / 1_000_000
        return seconds * 1000
    }
}

/// Память процесса: phys_footprint (то, что показывает Activity Monitor) и resident size (RSS).
struct MemorySample {
    var footprint: UInt64
    var resident: UInt64

    static func current() -> MemorySample {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return MemorySample(footprint: 0, resident: 0) }
        return MemorySample(footprint: info.phys_footprint, resident: info.resident_size)
    }

    func max(_ other: MemorySample) -> MemorySample {
        MemorySample(footprint: Swift.max(footprint, other.footprint), resident: Swift.max(resident, other.resident))
    }

    var megabytes: [String: Double] {
        func mb(_ bytes: UInt64) -> Double { (Double(bytes) / 1_048_576 * 10).rounded() / 10 }
        return ["footprint": mb(footprint), "rss": mb(resident)]
    }
}
