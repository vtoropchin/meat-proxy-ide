import AppKit
import Core
import SwiftUI

/// Действия меню проекта в заголовке окна. Открытые и недавние проекты и переходы между ними
/// даёт `WindowManager`; без него меню состоит из «Open…» и «Clone Repository…» без эффекта.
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

/// Строит нативное меню проекта; показ (`popUp`) — в кнопке.
@MainActor
enum ProjectMenuBuilder {
    static func menu(current: ProjectLocation, actions: ProjectMenuActions, homeDirectory: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem(title: "Open…", action: actions.chooseAndOpen))
        menu.addItem(ActionMenuItem(title: "Clone Repository…", action: actions.clone))
        let (open, recent) = actions.projects()
        let sections = ProjectMenu.sections(
            current: current, open: open, recent: recent, homeDirectory: homeDirectory)
        for section in sections {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: section.title))
            for item in section.items {
                let project = item.project
                let select = section.kind == .open ? actions.focus : actions.openRecent
                let row = ActionMenuItem(title: item.name) { select(project) }
                row.attributedTitle = title(of: item)
                row.image = ProjectAvatarStyle.image(for: project, size: 20)
                row.state = item.isCurrent ? .on : .off
                menu.addItem(row)
            }
        }
        return menu
    }

    private static func title(of item: ProjectMenu.Item) -> NSAttributedString {
        let title = NSMutableAttributedString(
            string: item.name, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        title.append(NSAttributedString(string: "\n" + item.displayPath, attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.theme(.textSecondary),
        ]))
        return title
    }
}

/// Пункт меню с замыканием: цель — сам пункт, поэтому живёт вместе с меню.
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, action handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @MainActor @objc private func run() {
        handler()
    }
}

/// Кнопка проекта: аватар, имя, шеврон. Левый и правый щелчок открывают одно меню под кнопкой.
struct ProjectTitleButton: View {
    let project: ProjectLocation
    let actions: @MainActor () -> ProjectMenuActions
    @State private var anchor = MenuAnchor()

    var body: some View {
        Button(action: showMenu) {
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
        .background(MenuAnchorView(anchor: anchor))
        .overlay(RightClickCatcher(action: showMenu))
        .help(project.path)
        .accessibilityLabel("Project \(project.name)")
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let menu = ProjectMenuBuilder.menu(current: project, actions: actions(), homeDirectory: NSHomeDirectory())
        let below = view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4
        // После возврата из действия кнопки: `popUp` — вложенный цикл событий, кнопка осталась бы нажатой.
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: below), in: view)
        }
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

@MainActor
private final class MenuAnchor {
    weak var view: NSView?
}

/// Невидимый вид под кнопкой: от него позиционируется меню.
private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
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
