import AppKit

/// Щелчок по списку внутри вью отдаёт ему фокус, чтобы ↑/↓ ходили по его строкам (в Git log —
/// по файлам, а не по коммитам).
/// SwiftUI `List` внутри `NSHostingView` по щелчку первым респондером не становится: выбор
/// меняется, а клавиатура остаётся у таблицы коммитов.
///
/// Распознаватель только смотрит на нажатие — в том числе на уже выбранную строку — и жест не
/// распознаёт: события доходят до списка как обычно. Фокус получает таблица под курсором: на
/// панели Pull Requests их две — список PR/MR и список файлов.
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
