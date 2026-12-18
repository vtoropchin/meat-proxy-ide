import AppKit
import Core
import SwiftUI

extension PanelDescriptor {
    /// Панель Pull Requests / Merge Requests (слева, после Commit). `makeModel` собирает
    /// вариант использования для окна (Main: хостинг и клиенты API). Панель ставит
    /// `context.openPullRequest`: созданный PR/MR открывается в ней.
    public static func pullRequestsPanel(
        makeModel: @escaping @MainActor (Repository) -> PullRequestListModel,
        makeCreateModel: (@MainActor (Repository) -> CreatePullRequestModel)? = nil
    ) -> PanelDescriptor {
        PanelDescriptor(
            id: .pullRequests, title: String(localized: "Pull Requests", table: "UIGit", comment: "Tool window title"), zone: .left, order: 300,
            icon: .octicon(.gitPullRequest)
        ) { context in
            guard let repository = context.repository else { return NSView() }
            return PullRequestsPanelView(context: context, model: makeModel(repository), makeCreateModel: makeCreateModel)
        }
        .requiringRepository()
    }
}

/// Вью панели: держит модель, окно диффа и автообновление (до закрытия окна проекта).
@MainActor
final class PullRequestsPanelView: NSView {
    let model: PullRequestListModel
    let diffWindow: PullRequestDiffWindowController
    private let context: ProjectContext
    private var refreshTask: Task<Void, Never>?
    private var closeObserver: (any NSObjectProtocol)?

    init(
        context: ProjectContext, model: PullRequestListModel,
        makeCreateModel: (@MainActor (Repository) -> CreatePullRequestModel)? = nil
    ) {
        self.context = context
        self.model = model
        diffWindow = PullRequestDiffWindowController(reader: model.repository.reader, sourceJump: context.diffSourceJump)
        super.init(frame: .zero)
        diffWindow.viewer.view.fileNavigation = DiffFileNavigation(
            neighborName: { [weak self] direction in
                guard let self, let path = self.model.openedFile else { return nil }
                return self.model.neighborFile(of: path, direction: direction)?.path.fileName
            },
            open: { [weak self] direction in
                guard let self, let path = self.model.openedFile,
                    let next = self.model.neighborFile(of: path, direction: direction)
                else { return }
                self.showDiff(of: next)
            })
        let hosting = NSHostingView(
            rootView: PullRequestsView(
                model: model,
                openDiff: { [weak self] file in self?.showDiff(of: file) },
                createPullRequest: makeCreateModel.map { make in
                    { @MainActor [weak self] in
                        guard let self else { return }
                        self.presentCreateSheet(make)
                    }
                }))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // Панели нет (окно пересобрано) — как стандартный обработчик: запомнить и открыть панель.
        context.openPullRequest = { [weak self, weak context] pullRequest in
            if let self {
                self.show(pullRequest)
            } else {
                context?.pendingPullRequest = pullRequest
                context?.layout.showPanel(.pullRequests)
            }
        }
        if let pending = context.pendingPullRequest {
            context.pendingPullRequest = nil
            show(pending)
        } else {
            Task { await model.load() }
        }
        let layout = context.layout
        refreshTask = Task { [model] in
            await model.runAutoRefresh(isVisible: { layout.isShowing(.pullRequests) })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Дифф файла PR/MR в окне; файл подсвечивается в списке (переход F7 / ⇧F7 идёт от него).
    func showDiff(of file: PullRequestListModel.ChangedFile) {
        guard let source = model.diffSource(for: file) else { return }
        model.openFile(file.path)
        diffWindow.show(source, number: model.selectedNumber)
        diffWindow.viewer.view.refreshFileNavigation()
    }

    /// Лист создания PR/MR над окном проекта — тот же, что у команды меню Git; модель собирает
    /// тот же `makeCreateModel` из Main.
    private func presentCreateSheet(_ make: @MainActor (Repository) -> CreatePullRequestModel) {
        guard let window = window?.windowController as? MainWindowController else { return }
        CreatePullRequestSheet.present(make(model.repository), over: window)
    }

    /// Открыть панель и выбрать PR/MR.
    func show(_ pullRequest: PullRequest) {
        context.layout.showPanel(.pullRequests)
        Task { await model.show(pullRequest) }
    }

    /// Автообновление живёт, пока открыто окно проекта: панель может временно уходить из
    /// иерархии при переключении панелей.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        diffWindow.close()
    }

    var isAutoRefreshing: Bool { refreshTask != nil }
}

/// Открыть страницу хостинга в браузере. Только http(s): адреса приходят с сервера.
@MainActor
enum BrowserLink {
    static func url(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string), let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http", url.host() != nil
        else { return nil }
        return url
    }

    static func open(_ string: String?) {
        guard let url = url(string) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - SwiftUI

struct PullRequestsView: View {
    @Bindable var model: PullRequestListModel
    let openDiff: @MainActor (PullRequestListModel.ChangedFile) -> Void
    /// Открыть лист создания PR/MR; `nil` — создание из панели не подключено.
    var createPullRequest: (@MainActor () -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.theme(.panelBackground))
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Picker(String(localized: "Filter", table: "UIGit", comment: "Picker label"), selection: $model.filter) {
                ForEach(PullRequestFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .labelsHidden()
            .controlSize(.small)
            Spacer(minLength: 0)
            if model.isRefreshing {
                ProgressView().controlSize(.small)
            }
            if let createPullRequest {
                CreateButton(model: model, action: createPullRequest)
            }
            Button {
                Task { await model.load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.icon)
            .help(String(localized: "Refresh", table: "UIGit", comment: "Button tooltip"))
            .accessibilityLabel(String(localized: "Refresh", table: "UIGit", comment: "Accessibility label"))
            .disabled(model.isRefreshing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable(let message):
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(.textSecondary))
                .multilineTextAlignment(.center)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            VStack(alignment: .leading, spacing: 0) {
                CurrentBranchCIView(model: model, createPullRequest: createPullRequest)
                if let failure = model.failure {
                    Text(failure)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.theme(.statusError))
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                }
                Divider()
                VSplitView {
                    PullRequestListView(model: model)
                        .frame(minHeight: 80)
                    if model.selectedItem != nil {
                        PullRequestDetailsView(model: model, openDiff: openDiff)
                            .frame(minHeight: 120)
                    }
                }
            }
        }
    }
}

/// Состояние кнопки «+»: доступность и подсказка (причина недоступности или «Create … Request…»).
struct CreateButtonState: Equatable {
    let isEnabled: Bool
    let help: String

    @MainActor init(model: PullRequestListModel) {
        let availability = model.createAvailability
        isEnabled = availability.isAvailable
        help = availability.reason ?? model.createActionTitle
    }
}

/// Кнопка «+» тулбара: создать PR/MR; недоступна с причиной в подсказке.
struct CreateButton: View {
    let model: PullRequestListModel
    let action: @MainActor () -> Void

    var body: some View {
        let state = CreateButtonState(model: model)
        Button(action: action) {
            Image(systemName: "plus")
        }
        .buttonStyle(.icon)
        .help(state.help)
        .accessibilityLabel(state.help)
        .disabled(!state.isEnabled)
    }
}

/// Статус CI текущей ветки — виден без перехода в браузер.
struct CurrentBranchCIView: View {
    let model: PullRequestListModel
    var createPullRequest: (@MainActor () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.theme(.textSecondary))
                Text(model.currentBranch ?? String(localized: "Detached HEAD", table: "UIGit", comment: "Current branch placeholder when HEAD is detached"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.theme(.textPrimary))
                    .lineLimit(1)
                if let item = model.currentBranchItem {
                    Button("#\(item.pullRequest.number)") {
                        Task { await model.select(item.pullRequest.number) }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .help(item.pullRequest.title)
                } else if model.currentBranch != nil, let createPullRequest {
                    let name = model.connection?.target.kind.pullRequestAbbreviation ?? "PR"
                    Button(String(localized: "Create \(name)…", table: "UIGit", comment: "Link in the current branch row; argument is PR or MR"), action: createPullRequest)
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .disabled(!model.createAvailability.isAvailable)
                        .help(model.createAvailability.reason ?? model.createActionTitle)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if let status = model.currentBranchCI {
                    CIBadge(state: status.state)
                    Text(CIText.summary(status))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.theme(.textSecondary))
                        .lineLimit(1)
                } else if model.currentBranchCommit == nil {
                    Text("No commits", tableName: "UIGit", comment: "Current branch has no commits").font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
                } else {
                    Text("CI status unknown", tableName: "UIGit", comment: "CI placeholder").font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
                }
                if let commit = model.currentBranchCommit {
                    Text(commit.short()).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.theme(.textDisabled))
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Current branch CI", table: "UIGit", comment: "Accessibility label"))
    }
}

struct PullRequestListView: View {
    @Bindable var model: PullRequestListModel

    var body: some View {
        let items = model.visibleItems
        if items.isEmpty {
            Text(emptyText)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(.textSecondary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(
                items,
                selection: Binding(
                    get: { model.selectedNumber },
                    set: { number in Task { await model.select(number) } })
            ) { item in
                PullRequestRow(item: item, isCurrentBranch: item.id == model.currentBranchItem?.id)
                    .hoverListRow(isSelected: model.selectedNumber == item.pullRequest.number)
                    .tag(item.pullRequest.number)
                    .contextMenu {
                        Button(String(localized: "Open in Browser", table: "UIGit", comment: "Button")) { BrowserLink.open(item.pullRequest.webURL) }
                    }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var emptyText: String {
        let name = model.connection?.target.kind.pullRequestAbbreviation ?? "PR"
        return switch model.filter {
        case .all: String(localized: "No open \(name)s", table: "UIGit", comment: "Empty list; argument is PR or MR")
        case .mine: model.user == nil ? String(localized: "Cannot tell who you are on the server", table: "UIGit", comment: "Empty list: the user is unknown") : String(localized: "You have no open \(name)s", table: "UIGit", comment: "Empty list; argument is PR or MR")
        case .reviewRequested: model.user == nil ? String(localized: "Cannot tell who you are on the server", table: "UIGit", comment: "Empty list: the user is unknown") : String(localized: "No reviews requested", table: "UIGit", comment: "Empty list")
        }
    }
}

struct PullRequestRow: View {
    let item: PullRequestListItem
    let isCurrentBranch: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if item.pullRequest.isDraft {
                    Text("Draft", tableName: "UIGit", comment: "Badge of a draft pull request").font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 4)
                        .background(Color.theme(.hoverBackground), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(Color.theme(.textSecondary))
                }
                Text(item.pullRequest.title)
                    .font(.system(size: 12, weight: isCurrentBranch ? .semibold : .regular))
                    .foregroundStyle(Color.theme(.textPrimary))
                    .lineLimit(1)
            }
            Text("#\(item.pullRequest.number) \(item.pullRequest.sourceBranch) → \(item.pullRequest.targetBranch) · \(item.author)")
                .font(.system(size: 11))
                .foregroundStyle(Color.theme(.textSecondary))
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

struct PullRequestDetailsView: View {
    let model: PullRequestListModel
    let openDiff: @MainActor (PullRequestListModel.ChangedFile) -> Void

    var body: some View {
        if let item = model.selectedItem {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    header(item)
                    checks
                    files
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private static func stateTitle(_ pullRequest: PullRequest) -> String {
        if pullRequest.isDraft { return String(localized: "Draft", table: "UIGit", comment: "Badge of a draft pull request") }
        return switch pullRequest.state {
        case .open: String(localized: "Open", table: "UIGit", comment: "Pull request state")
        case .closed: String(localized: "Closed", table: "UIGit", comment: "Pull request state")
        case .merged: String(localized: "Merged", table: "UIGit", comment: "Pull request state")
        }
    }

    private func header(_ item: PullRequestListItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.pullRequest.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.theme(.textPrimary))
                .textSelection(.enabled)
            Text(
                "#\(item.pullRequest.number) · \(Self.stateTitle(item.pullRequest)) · \(item.author)"
            )
            .font(.system(size: 11))
            .foregroundStyle(Color.theme(.textSecondary))
            Text("\(item.pullRequest.sourceBranch) → \(item.pullRequest.targetBranch)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.theme(.textSecondary))
            if !item.reviewers.isEmpty {
                Text(String(localized: "Reviewers: \(item.reviewers.joined(separator: ", "))", table: "UIGit", comment: "Pull request details; argument is a list of users"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
            }
            Button(String(localized: "Open in Browser", table: "UIGit", comment: "Button")) { BrowserLink.open(item.pullRequest.webURL) }
                .controlSize(.small)
        }
    }

    @ViewBuilder private var checks: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Checks", tableName: "UIGit", comment: "Section header: CI checks").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.theme(.textSecondary))
                if let status = model.selectedCI {
                    CIBadge(state: status.state)
                    if let url = status.webURL {
                        Button(String(localized: "Pipeline", table: "UIGit", comment: "Link to the CI pipeline")) { BrowserLink.open(url) }.buttonStyle(.link).font(.system(size: 11))
                    }
                }
            }
            if let status = model.selectedCI {
                ForEach(status.checks) { check in
                    HStack(spacing: 6) {
                        CIBadge(state: check.state)
                        if check.webURL != nil {
                            Button(check.name) { BrowserLink.open(check.webURL) }
                                .buttonStyle(.link)
                                .font(.system(size: 11))
                        } else {
                            Text(check.name).font(.system(size: 11)).foregroundStyle(Color.theme(.textPrimary))
                        }
                    }
                }
                if status.checks.isEmpty {
                    Text("No checks", tableName: "UIGit", comment: "No CI checks").font(.system(size: 11)).foregroundStyle(Color.theme(.textDisabled))
                }
            } else if model.files == .loading {
                ProgressView().controlSize(.small)
            } else {
                Text("CI status unknown", tableName: "UIGit", comment: "CI placeholder").font(.system(size: 11)).foregroundStyle(Color.theme(.textDisabled))
            }
        }
    }

    @ViewBuilder private var files: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Files", tableName: "UIGit", comment: "Section header: changed files").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.theme(.textSecondary))
            switch model.files {
            case .loading?, nil:
                ProgressView().controlSize(.small)
            case .failed(let message)?:
                Text(message).font(.system(size: 11)).foregroundStyle(Color.theme(.statusError))
            case .loaded(let changed)?:
                if changed.isEmpty {
                    Text("No changes", tableName: "UIGit", comment: "Pull request has no changed files").font(.system(size: 11)).foregroundStyle(Color.theme(.textDisabled))
                }
                ForEach(changed) { file in
                    Button {
                        openDiff(file)
                    } label: {
                        HStack(spacing: 6) {
                            Text(ChangeText.letter(file.change))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(ChangeText.color(file.change))
                            Text(file.oldPath.map { "\($0.rawValue) → \(file.path.rawValue)" } ?? file.path.rawValue)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.theme(.textPrimary))
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    .buttonStyle(.icon(.fitting(horizontal: 4, vertical: 2)))
                    .background(file.path == model.openedFile ? Color.theme(.selectionBackground) : .clear)
                    .help(String(localized: "Show diff", table: "UIGit", comment: "File row tooltip"))
                }
            }
        }
    }
}

/// Значок состояния CI.
struct CIBadge: View {
    let state: CIState

    var body: some View {
        Image(systemName: CIText.symbol(state))
            .foregroundStyle(CIText.color(state))
            .font(.system(size: 11))
            .help(state.title)
            .accessibilityLabel(state.title)
    }
}

enum CIText {
    static func symbol(_ state: CIState) -> String {
        switch state {
        case .none: "circle.dashed"
        case .pending: "clock"
        case .running: "circle.dotted.circle"
        case .success: "checkmark.circle.fill"
        case .failure: "xmark.circle.fill"
        case .canceled: "slash.circle"
        case .skipped: "arrow.uturn.right.circle"
        }
    }

    @MainActor static func color(_ state: CIState) -> Color {
        switch state {
        case .success: .theme(.statusSuccess)
        case .failure: .theme(.statusError)
        case .pending, .running: .theme(.statusWarning)
        case .none, .canceled, .skipped: .theme(.textSecondary)
        }
    }

    /// «Failed: 1 of 3 checks failed» и т.п.
    static func summary(_ status: CIStatus) -> String {
        let total = status.checks.count
        guard total > 0 else { return CIState.none.title }
        let count = { (state: CIState) in status.checks.filter { $0.state == state }.count }
        let detail: String =
            switch status.state {
            case .failure: String(localized: "\(count(.failure)) of \(total) failed", table: "UIGit", comment: "CI summary: failed checks, total")
            case .running, .pending:
                String(localized: "\(count(.success)) of \(total) passed, \(count(.running) + count(.pending)) in progress", table: "UIGit", comment: "CI summary: passed, total, running")
            case .success: total == 1 ? String(localized: "1 check", table: "UIGit", comment: "CI summary, exactly one") : String(localized: "\(total) checks", table: "UIGit", comment: "CI summary")
            case .canceled: String(localized: "\(count(.canceled)) of \(total) canceled", table: "UIGit", comment: "CI summary: canceled checks, total")
            case .skipped, .none: String(localized: "\(total) skipped", table: "UIGit", comment: "CI summary: number of skipped checks")
            }
        return "\(status.state.title): \(detail)"
    }
}

enum ChangeText {
    static func letter(_ change: FileDiff.Change) -> String {
        switch change {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        }
    }

    @MainActor static func color(_ change: FileDiff.Change) -> Color {
        switch change {
        case .modified: .theme(.fileStatusModified)
        case .added, .copied: .theme(.fileStatusAdded)
        case .deleted: .theme(.fileStatusDeleted)
        case .renamed: .theme(.fileStatusRenamed)
        }
    }
}

/// Окно диффа файла PR/MR (только просмотр); одно на панель, файл меняется.
@MainActor
final class PullRequestDiffWindowController: NSWindowController {
    let viewer: DiffViewerController

    init(reader: any DiffReading, sourceJump: DiffSourceJumpAction? = nil) {
        viewer = DiffViewerController(reader: reader)
        viewer.view.sourceJump = sourceJump
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = viewer.view
        window.setFrameAutosaveName("pullRequestDiff")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Показать дифф и вывести окно вперёд.
    func show(_ source: DiffSource, number: Int?) {
        window?.title = number.map { "#\($0): \(source.path.rawValue)" } ?? source.path.rawValue
        viewer.show(source)
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
