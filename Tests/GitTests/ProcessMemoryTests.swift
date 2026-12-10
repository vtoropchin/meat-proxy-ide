import Darwin
import Foundation
import Testing
@testable import Git

/// Бюджет памяти: чтение большого вывода процесса не держит все порции до конца процесса.
/// Без своего autorelease-пула на порцию 4 МБ вывода стоили ~900 МБ пика.
@Suite(.serialized) struct ProcessMemoryTests {
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    @Test func largeOutputIsReadWithBoundedMemory() async throws {
        // Много мелких записей с ожиданием, как пишет `git log`: читатель получает маленькие порции.
        let lines = 200_000
        let script = "BEGIN { for (i = 0; i < \(lines); i++) { printf \"%019d\\n\", i; fflush() } }"
        let before = Self.footprint()
        let sampler = Task.detached(priority: .high) { () -> UInt64 in
            var peak: UInt64 = 0
            while !Task.isCancelled {
                peak = max(peak, Self.footprint())
                try? await Task.sleep(for: .milliseconds(2))
            }
            return peak
        }
        let output = try await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/awk"), arguments: [script],
            currentDirectory: nil, environment: [:])
        sampler.cancel()
        let peak = await sampler.value
        #expect(output.stdout.count == lines * 20)
        let growth = Double(peak > before ? peak - before : 0) / 1_048_576
        print("process-memory: 4 MB output, footprint growth \(growth) MB")
        // Footprint общий на процесс тестов, параллельные наборы добавляют до ~100 МБ. В одиночку —
        // ~10 МБ; без autorelease-пула на порцию — ~900 МБ: порог между ними.
        #expect(growth < 400, "footprint grew by \(growth) MB")
    }

    @Test func streamedLinesAreReadWithBoundedMemory() async throws {
        let lines = 200_000
        let script = "BEGIN { for (i = 0; i < \(lines); i++) { printf \"%019d\\n\", i; fflush() } }"
        let before = Self.footprint()
        var peak = before
        var received = 0
        for try await event in LineStreamProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/awk"), arguments: [script],
            directory: URL(fileURLWithPath: "/"), environment: [:])
        {
            if case .lines(let batch) = event { received += batch.count }
            peak = max(peak, Self.footprint())
        }
        #expect(received == lines)
        let growth = Double(peak - before) / 1_048_576
        print("process-memory: streamed 200k lines, footprint growth \(growth) MB")
        // Страховка: в одиночку ~4 МБ, параллельные наборы тестов добавляют десятки мегабайт.
        #expect(growth < 200, "footprint grew by \(growth) MB")
    }
}
