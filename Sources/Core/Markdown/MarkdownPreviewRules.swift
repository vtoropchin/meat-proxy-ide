/// Пропорциональная синхронизация прокрутки: та же доля прокручиваемой высоты.
public enum ScrollProportion {
    public static func offset(
        of offset: Double, content: Double, viewport: Double, targetContent: Double, targetViewport: Double
    ) -> Double {
        let range = content - viewport
        let targetRange = targetContent - targetViewport
        guard range > 0, targetRange > 0 else { return 0 }
        return min(max(offset / range, 0), 1) * targetRange
    }
}

/// Отложенное действие: новое планирование отменяет прежнее (перерисовка после паузы в наборе).
@MainActor
public final class DelayedRefresh {
    private let delay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var task: Task<Void, Never>?

    /// `sleep` — ожидание паузы; в тестах — управляемое.
    public init(
        delay: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.sleep = sleep
    }

    public func schedule(_ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        let delay = delay
        let sleep = sleep
        task = Task {
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            action()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}
