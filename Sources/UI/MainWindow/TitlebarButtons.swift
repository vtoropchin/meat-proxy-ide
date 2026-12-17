import AppKit
import Core
import SwiftUI

/// Действия попапа проектов в заголовке окна. Открытые и недавние проекты и переходы между ними
/// даёт `WindowManager`; без него попап состоит из «Open…» и «Clone Repository…» без эффекта.
struct ProjectMenuActions {
    var projects: @MainActor () -> (open: [ProjectLocation], recent: [ProjectLocation]) = { ([], []) }
    var chooseAndOpen: @MainActor () -> Void = {}
    var clone: @MainActor () -> Void = {}
    /// Вывести вперёд окно открытого проекта.
    var focus: @MainActor (ProjectLocation) -> Void = { _ in }
    /// Открыть недавний проект, как из Welcome.
    var openRecent: @MainActor (ProjectLocation) -> Void = { _ in }
}

/// Кнопки проекта и ветки в заголовке окна проекта, после светофора.
final class TitlebarButtonsController: NSTitlebarAccessoryViewController {
    let projectButton: NSView
    /// `nil` — папка без git.
    let branchButton: NSView?

    init(context: ProjectContext, actions: @escaping @MainActor () -> ProjectMenuActions) {
        let project = TitlebarHostingView(rootView: ProjectTitleButton(project: context.project, actions: actions))
        var branch: TitlebarHostingView<BranchTitleButton>?
        if let repository = context.repository, let branches = context.branches {
            branch = TitlebarHostingView(rootView: BranchTitleButton(repository: repository, branches: branches))
        }
        projectButton = project
        branchButton = branch
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .leading
        project.onSizeChange = { [weak self] in self?.fitToButtons() }
        branch?.onSizeChange = { [weak self] in self?.fitToButtons() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let stack = NSStackView(views: [projectButton] + [branchButton].compactMap { $0 })
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        stack.setFrameSize(stack.fittingSize)
        view = stack
    }

    /// Ширину аксессуара AppKit берёт из размера вью и сам за содержимым не следит:
    /// после смены имени ветки кнопки иначе наезжают друг на друга.
    private func fitToButtons() {
        guard isViewLoaded else { return }
        let width = view.fittingSize.width
        if abs(view.frame.width - width) > 0.5 {
            view.setFrameSize(NSSize(width: width, height: view.frame.height))
        }
    }
}

/// Хостинг кнопки заголовка: сообщает, что размер содержимого изменился.
private final class TitlebarHostingView<Content: View>: NSHostingView<Content> {
    var onSizeChange: @MainActor () -> Void = {}

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        Task { @MainActor [weak self] in self?.onSizeChange() }
    }
}

/// Рисует аватар проекта: скруглённый квадрат с инициалами.
enum ProjectAvatarStyle {
    static func color(for project: ProjectLocation) -> NSColor {
        let palette = ProjectAvatarPalette.backgrounds
        return palette[ProjectAvatar.colorIndex(forPath: project.path, count: palette.count)]
    }

    static func image(for project: ProjectLocation, size: CGFloat) -> NSImage {
        let color = color(for: project)
        let initials = ProjectAvatar.initials(of: project.name)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: size * 0.28, yRadius: size * 0.28).fill()
            let text = NSAttributedString(string: initials, attributes: [
                .font: NSFont.systemFont(ofSize: size * 0.45, weight: .semibold),
                .foregroundColor: ProjectAvatarPalette.text,
            ])
            let bounds = text.size()
            text.draw(at: NSPoint(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2))
            return true
        }
    }
}

/// Открыт ли попап кнопки проекта. Ссылочный тип: левый и правый щелчок переключают одно состояние.
@MainActor @Observable
final class ProjectPopoverPresentation {
    var isPresented = false
}

/// Кнопка проекта: аватар, имя, шеврон. Левый и правый щелчок открывают попап проектов под кнопкой,
/// повторный — закрывает, как у кнопки ветки.
struct ProjectTitleButton: View {
    let project: ProjectLocation
    let actions: @MainActor () -> ProjectMenuActions
    @State var presentation = ProjectPopoverPresentation()

    var body: some View {
        @Bindable var presentation = presentation
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(nsImage: ProjectAvatarStyle.image(for: project, size: 20))
                    .accessibilityHidden(true)
                OpticallyCentered(font: .systemFont(ofSize: 13, weight: .semibold)) {
                    Text(project.name).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 220)
                .fixedSize()
                TitleChevron()
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.theme(.textPrimary))
        }
        .buttonStyle(.icon(.fitting(horizontal: 4, vertical: 2), cornerRadius: 6))
        .overlay(RightClickCatcher(action: toggle))
        .help(project.path)
        .accessibilityLabel(String(localized: "Project \(project.name)", table: "UIWorkspace", comment: "Accessibility label of the project button; %@ is the project name"))
        .popover(isPresented: $presentation.isPresented, arrowEdge: .bottom) { popover }
    }

    /// Списки проектов читаются при каждом открытии попапа.
    var sections: [ProjectMenu.Section] {
        let (open, recent) = actions().projects()
        return ProjectMenu.sections(current: project, open: open, recent: recent, homeDirectory: NSHomeDirectory())
    }

    private var popover: some View {
        ProjectsPopover(sections: sections, activate: activate) { presentation.isPresented = false }
    }

    func toggle() {
        presentation.isPresented.toggle()
    }

    func activate(_ row: ProjectSwitcher.Row) {
        presentation.isPresented = false
        let actions = actions()
        // После обработки события: попап успевает закрыться до панели выбора папки или смены окна.
        DispatchQueue.main.async { actions.activate(row) }
    }
}

struct TitleChevron: View {
    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Color.theme(.textSecondary))
            .accessibilityHidden(true)
    }
}

/// Ловит только правый щелчок (и ⌃-щелчок); остальные события проходят к кнопке.
private struct RightClickCatcher: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> CatcherView {
        CatcherView()
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.action = action
    }

    final class CatcherView: NSView {
        var action: @MainActor () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            switch event.type {
            case .rightMouseDown: break
            case .leftMouseDown where event.modifierFlags.contains(.control): break
            default: return nil
            }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) {
            action()
        }

        override func mouseDown(with event: NSEvent) {
            action()
        }
    }
}
