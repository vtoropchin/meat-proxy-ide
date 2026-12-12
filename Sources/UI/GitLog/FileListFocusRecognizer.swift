import AppKit

/// Щелчок по списку файлов коммита отдаёт списку фокус, чтобы ↑/↓ выбирали файлы, а не коммиты.
/// SwiftUI `List` внутри `NSHostingView` по щелчку первым респондером не становится: выбор
/// меняется, а клавиатура остаётся у таблицы коммитов.
///
/// Распознаватель только смотрит на нажатие — в том числе на уже выбранную строку — и жест не
/// распознаёт: события доходят до списка как обычно. Список — единственная таблица внутри вью,
/// к которому он прикреплён.
final class FileListFocusRecognizer: NSGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        delaysPrimaryMouseButtonEvents = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func mouseDown(with event: NSEvent) {
        defer { state = .failed }
        guard let view, let parent = view.superview else { return }
        var hit = view.hitTest(parent.convert(event.locationInWindow, from: nil))
        while let candidate = hit, candidate !== view {
            if let list = candidate as? NSTableView {
                list.window?.makeFirstResponder(list)
                return
            }
            hit = candidate.superview
        }
    }
}
