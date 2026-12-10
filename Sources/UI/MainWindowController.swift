import AppKit
import Core
import SwiftUI

/// Окно проекта: одно на репозиторий. Пока пустое: зоны панелей появятся в своих задачах.
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public let project: ProjectLocation
    /// Окно закрыто пользователем или приложением; ставит `WindowManager`.
    var onClose: () -> Void = {}

    public init(project: ProjectLocation) {
        self.project = project
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // Окно живёт столько же, сколько контроллер: ARC, а не AppKit release-on-close.
        window.isReleasedWhenClosed = false
        // Восстановление окон ведёт Workspace, не системная state restoration.
        window.isRestorable = false
        window.title = project.name
        window.subtitle = project.path
        window.representedURL = URL(fileURLWithPath: project.path, isDirectory: true)
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = NSHostingView(rootView: EmptyRootView())
        window.center()
        // Размер и место окна запоминаются для каждого проекта отдельно.
        window.setFrameAutosaveName("project:\(project.path)")
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

struct EmptyRootView: View {
    var body: some View {
        Color.theme(.panelBackground).frame(minWidth: 600, minHeight: 400)
    }
}
