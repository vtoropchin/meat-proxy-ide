/// Распознаёт двойное нажатие модификатора (⇧⇧ в JetBrains) по потоку событий клавиатуры.
///
/// Нажатие засчитывается, если модификатор нажат один, без других клавиш, и отпущен не позже
/// `interval` после нажатия. Двойное — второе нажатие начато не позже `interval` после
/// отпускания первого. Время — секунды монотонных часов события (в AppKit `NSEvent.timestamp`),
/// поэтому часы не нужны.
public struct DoubleTapDetector: Sendable {
    public enum Event: Sendable {
        /// Изменился набор зажатых модификаторов.
        case modifiers(KeyModifiers, at: Double)
        /// Нажата обычная клавиша: идущее нажатие модификатора — часть сочетания, не жест.
        case keyDown(at: Double)
    }

    public let interval: Double

    private var held: KeyModifiers = []
    private var press: (key: ModifierKey, start: Double, clean: Bool)?
    private var lastTap: (key: ModifierKey, end: Double)?

    public init(interval: Double = 0.4) {
        self.interval = interval
    }

    /// Обработать событие; возвращает модификатор, если только что завершилось двойное нажатие.
    public mutating func handle(_ event: Event) -> ModifierKey? {
        switch event {
        case .keyDown:
            press?.clean = false
            lastTap = nil
            return nil
        case let .modifiers(modifiers, time):
            let previous = held
            held = modifiers
            let keys = modifiers.keys
            if keys.isEmpty {
                return release(at: time)
            }
            if keys.count == 1, previous.isEmpty, let key = keys.first {
                press = (key, time, true)
            } else {
                // Второй модификатор или смена набора без отпускания: это сочетание, не жест.
                press?.clean = false
                lastTap = nil
            }
            return nil
        }
    }

    private mutating func release(at time: Double) -> ModifierKey? {
        defer { press = nil }
        guard let press, press.clean, time - press.start <= interval else {
            lastTap = nil
            return nil
        }
        if let lastTap, lastTap.key == press.key, press.start - lastTap.end <= interval {
            self.lastTap = nil
            return press.key
        }
        lastTap = (press.key, time)
        return nil
    }
}
