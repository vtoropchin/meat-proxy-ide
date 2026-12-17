import AppKit
import Core
import SwiftUI

extension PanelID {
    /// Панель конфликтов merge/rebase (нижняя зона).
    public static let conflicts: PanelID = "conflicts"
}

extension PanelDescriptor {
    /// Конфликты незавершённой операции. `agentCommand` — команда агента для «Ask Agent ▸ Run
    /// in Terminal» (например `claude`), читается при каждом запуске (настройка Main).
    public static func conflictsPanel(agentCommand: @escaping @MainActor () -> String) -> PanelDescriptor {
        PanelDescriptor(
            id: .conflicts, title: String(localized: "Conflicts", table: "UIGit", comment: "Tool window title"), zone: .bottom, order: 250, symbol: "exclamationmark.triangle"
        ) { context in
            guard context.repository != nil else { return NSView() }
            return ConflictsPanelView(context: context, agentCommand: agentCommand)
        }
        .requiringRepository()
    }
}

/// Панель конфликтов: SwiftUI-содержимое и связь с окном (буфер обмена, терминал, редактор).
@MainActor
public final class ConflictsPanelView: NSView {
    let model: ConflictsModel
    private let context: ProjectContext
    private let agentCommand: @MainActor () -> String
    /// Сообщение панели о действиях «Ask Agent» (у модели — о git-операциях).
    let agentNotice = AgentNotice()
    /// Буфер обмена; в тестах — свой, чтобы не трогать общий.
    var pasteboard: NSPasteboard = .general

    public init(context: ProjectContext, agentCommand: @escaping @MainActor () -> String) {
        self.context = context
        self.agentCommand = agentCommand
        guard let repository = context.repository else {
            preconditionFailure("Панель конфликтов создаётся только в окне с репозиторием")
        }
        model = ConflictsModel(repository: repository)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        let host = NSHostingView(
            rootView: ConflictsView(
                model: model, notice: agentNotice,
                actions: ConflictsViewActions(
                    copyPrompt: { [weak self] in self?.copyPrompt() },
                    runAgent: { [weak self] in self?.runAgentInTerminal() },
                    openFile: { [weak self] path in self?.context.openFile(path) },
                    agentTitle: { [weak self] in self.map { String(localized: "Run \"\($0.agentName)\" in Terminal", table: "UIGit", comment: "Agent menu item; argument is the agent command") }
                        ?? String(localized: "Run in Terminal", table: "UIGit", comment: "Agent menu item") })))
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var agentName: String {
        let command = agentCommand().trimmingCharacters(in: .whitespaces)
        return command.isEmpty ? "claude" : command
    }

    /// Скопировать промпт агенту в буфер обмена.
    func copyPrompt() {
        pasteboard.clearContents()
        pasteboard.setString(model.agentPrompt, forType: .string)
        agentNotice.text = String(localized: "Prompt copied. Paste it into your agent.", table: "UIGit", comment: "Notice in the Conflicts panel")
    }

    /// Открыть панель Terminal и запустить агента с промптом в новой вкладке. Терминала нет —
    /// промпт копируется в буфер.
    func runAgentInTerminal() {
        guard context.layout.zone(of: .terminal) != nil else {
            copyPrompt()
            agentNotice.text = String(localized: "No terminal panel: the prompt is copied instead.", table: "UIGit", comment: "Notice in the Conflicts panel")
            return
        }
        // Терминал в той же нижней зоне вытеснит эту панель из окна: окно запоминается до показа.
        let window = window
        context.layout.showPanel(.terminal)
        // Панель терминала добавляется в окно при обновлении раскладки — после него.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self else { return }
            guard let terminal = window?.contentView.flatMap(TerminalPanelView.find(in:)) else {
                self.copyPrompt()
                self.agentNotice.text = String(localized: "The terminal is not available: the prompt is copied instead.", table: "UIGit", comment: "Notice in the Conflicts panel")
                return
            }
            let line: String
            do {
                line = AgentShellCommand.line(agent: self.agentName, promptFile: try AgentShellCommand.writePrompt(self.model.agentPrompt))
            } catch {
                self.copyPrompt()
                self.agentNotice.text = String(localized: "Could not save the prompt for the agent: it is copied instead.", table: "UIGit", comment: "Notice in the Conflicts panel")
                return
            }
            terminal.run(line)
            terminal.focusTerminal()
            self.agentNotice.text = String(localized: "Started \(self.agentName) in the terminal.", table: "UIGit", comment: "Notice in the Conflicts panel; argument is the agent command")
        }
    }
}

/// Сообщение панели о действиях с агентом.
@MainActor
@Observable
final class AgentNotice {
    var text: String?
}

/// Действия, которым нужно окно, а не модель.
struct ConflictsViewActions {
    let copyPrompt: @MainActor () -> Void
    let runAgent: @MainActor () -> Void
    let openFile: @MainActor (RepoPath) -> Void
    let agentTitle: @MainActor () -> String
}

/// Содержимое панели: заголовок операции, кнопки разрешения, список файлов, Continue/Skip/Abort.
struct ConflictsView: View {
    @Bindable var model: ConflictsModel
    let notice: AgentNotice
    let actions: ConflictsViewActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.operation == .none {
                emptyState
            } else {
                header
                toolbar
                fileList
                footer
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.theme(.panelBackground))
        .task(id: model.repository.revision) { await model.refreshDetails() }
        .alert(model.failure?.title ?? "", isPresented: failurePresented, presenting: model.failure) { _ in
            Button(String(localized: "OK", table: "UIGit", comment: "Alert button")) { model.dismissFailure() }
        } message: { failure in
            Text(failure.details.isEmpty ? failure.explanation : "\(failure.explanation)\n\n\(failure.details)")
        }
    }

    private var failurePresented: Binding<Bool> {
        Binding(get: { model.failure != nil }, set: { if !$0 { model.dismissFailure() } })
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 22))
                .foregroundStyle(Color.theme(.textSecondary))
            Text("No merge or rebase in progress", tableName: "UIGit", comment: "Empty state of the Conflicts panel")
                .foregroundStyle(Color.theme(.textSecondary))
            if let notice = model.notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.headline)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(statusLine)
                .font(.system(size: 11))
                .foregroundStyle(Color.theme(.textSecondary))
                .lineLimit(2)
        }
    }

    private var statusLine: String {
        if let activity = model.activity { return activity }
        if let text = notice.text { return text }
        if let notice = model.notice { return notice }
        let count = model.files.count
        if count == 0 { return String(localized: "All conflicts are resolved. Continue the operation or abort it.", table: "UIGit", comment: "Conflicts panel summary") }
        return count == 1 ? String(localized: "1 conflicted file", table: "UIGit", comment: "Conflicts panel summary, exactly one") : String(localized: "\(count) conflicted files", table: "UIGit", comment: "Conflicts panel summary")
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button(String(localized: "Accept Yours", table: "UIGit", comment: "Conflicts panel action")) { Task { await model.accept(.yours) } }
                .help(sideHelp(.yours))
                .disabled(!model.canResolveSelection)
            Button(String(localized: "Accept Theirs", table: "UIGit", comment: "Conflicts panel action")) { Task { await model.accept(.theirs) } }
                .help(sideHelp(.theirs))
                .disabled(!model.canResolveSelection)
            Button(String(localized: "Mark as Resolved", table: "UIGit", comment: "Conflicts panel action")) { Task { await model.markResolved() } }
                .help(String(localized: "The selected files are already fixed by hand: stage them as they are", table: "UIGit", comment: "Button tooltip"))
                .disabled(!model.canResolveSelection)
            Spacer()
            Menu(String(localized: "Ask Agent", table: "UIGit", comment: "Conflicts panel menu")) {
                Button(String(localized: "Copy Prompt", table: "UIGit", comment: "Conflicts panel action")) { actions.copyPrompt() }
                Button(actions.agentTitle()) { actions.runAgent() }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.files.isEmpty)
            .help(String(localized: "Prompt for an AI agent with the conflicted files and the operation context", table: "UIGit", comment: "Menu tooltip"))
        }
        .disabled(model.isBusy)
        .controlSize(.small)
    }

    private func sideHelp(_ side: ConflictSide) -> String {
        let base = side == .yours
            ? String(localized: "Keep your version of the selected files", table: "UIGit", comment: "Button tooltip")
            : String(localized: "Take the incoming version of the selected files", table: "UIGit", comment: "Button tooltip")
        guard model.operation == .rebase else { return base }
        return base + " " + (side == .yours
            ? String(localized: "(your commit being rebased)", table: "UIGit", comment: "Button tooltip suffix during rebase: what \"yours\" means")
            : String(localized: "(the branch you rebase onto)", table: "UIGit", comment: "Button tooltip suffix during rebase: what \"theirs\" means"))
    }

    private var fileList: some View {
        List(selection: $model.selection) {
            ForEach(model.files) { file in
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.theme(.fileStatusConflicted))
                        .font(.system(size: 10))
                    Text(file.path.rawValue)
                        .foregroundStyle(Color.theme(.fileStatusConflicted))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(file.description)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.theme(.textSecondary))
                }
                .hoverListRow(isSelected: model.selection.contains(file.path))
                .tag(file.path)
                .contextMenu { rowMenu(file) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: RepoPath.self) { _ in
        } primaryAction: { paths in
            paths.sorted().forEach(actions.openFile)
        }
    }

    @ViewBuilder
    private func rowMenu(_ file: ConflictFile) -> some View {
        Button(String(localized: "Accept Yours", table: "UIGit", comment: "Conflicts panel action")) { Task { await model.accept(.yours, paths: [file.path]) } }
        Button(String(localized: "Accept Theirs", table: "UIGit", comment: "Conflicts panel action")) { Task { await model.accept(.theirs, paths: [file.path]) } }
        Button(String(localized: "Mark as Resolved", table: "UIGit", comment: "Conflicts panel action")) { Task { await model.markResolved(paths: [file.path]) } }
        Divider()
        Button(String(localized: "Open in Editor", table: "UIGit", comment: "Conflicts panel action")) { actions.openFile(file.path) }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Spacer()
            if model.operation != .merge {
                Button(model.title(for: .skip)) { Task { await model.control(.skip) } }
                    .disabled(!model.canSkip)
                    .help(String(localized: "Drop the commit that stopped on conflicts and go on", table: "UIGit", comment: "Button tooltip"))
            }
            Button(model.title(for: .abort)) { Task { await model.control(.abort) } }
                .disabled(!model.canAbort)
            Button(model.title(for: .continue)) { Task { await model.control(.continue) } }
                .disabled(!model.canContinue)
        }
        .controlSize(.small)
    }
}
