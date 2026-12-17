import AppKit
import Core
import SwiftUI

extension CommandID {
    public static let createPullRequest: CommandID = "createPullRequest"
}

extension Command {
    /// «Create Pull Request…» (меню Git): лист создания PR/MR над окном проекта.
    /// `makeModel` собирает вариант использования для окна (Main: хостинг и клиенты API).
    public static func createPullRequest(
        makeModel: @escaping @MainActor (Repository) -> CreatePullRequestModel
    ) -> Command {
        .projectWindow(
            .createPullRequest, String(localized: "Create Pull Request…", table: "UIGit", comment: "Git menu item"), MenuPlacement(.git, group: 8, order: 100),
            isEnabled: { $0.context.repository != nil },
            perform: { window in
                guard let repository = window.context.repository else { return }
                CreatePullRequestSheet.present(makeModel(repository), over: window)
            })
    }
}

/// Лист «Create Pull Request / Merge Request» над окном проекта.
@MainActor
public enum CreatePullRequestSheet {
    /// Показать лист; после создания PR/MR вызывается `context.openPullRequest`.
    public static func present(_ model: CreatePullRequestModel, over window: MainWindowController) {
        guard let parent = window.window, parent.attachedSheet == nil else { return }
        let context = window.context
        model.onCreated = { context.openPullRequest($0) }
        let sheet = makeWindow(model) { [weak parent] sheet in parent?.endSheet(sheet) }
        parent.beginSheet(sheet)
        Task { await model.load() }
    }

    /// Окно листа (отдельно — для тестов без показа).
    static func makeWindow(_ model: CreatePullRequestModel, close: @escaping @MainActor (NSWindow) -> Void) -> NSWindow {
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 460), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.backgroundColor = .theme(.windowBackground)
        sheet.contentView = NSHostingView(
            rootView: CreatePullRequestView(model: model, close: { [weak sheet] in sheet.map(close) }))
        return sheet
    }
}

struct CreatePullRequestView: View {
    @Bindable var model: CreatePullRequestModel
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create \(model.kindName)", tableName: "UIGit", comment: "Sheet title or button; argument is Pull Request or Merge Request").font(.headline).foregroundStyle(Color.theme(.textPrimary))
            content
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 400, alignment: .topLeading)
        .background(Color.theme(.panelBackground))
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            buttons(primary: nil)
        case .unavailable(let reason):
            Text(reason).foregroundStyle(Color.theme(.statusError)).textSelection(.enabled)
            Spacer()
            buttons(primary: nil)
        case .created(let pr):
            created(pr)
        case .ready, .working:
            form
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(model.sourceBranch).bold()
                    Image(systemName: "arrow.right")
                    Picker(String(localized: "Target branch", table: "UIGit", comment: "Picker label"), selection: targetBinding) {
                        ForEach(targetChoices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    if let remote = model.remote { Text("on \(remote.name)", tableName: "UIGit", comment: "Target branch location; argument is the remote name").foregroundStyle(Color.theme(.textSecondary)) }
                }
                .foregroundStyle(Color.theme(.textPrimary))
                TextField(String(localized: "Title", table: "UIGit", comment: "Pull request title field"), text: $model.title).textFieldStyle(.roundedBorder).noFocusRing()
                TextEditor(text: $model.body)
                    .noFocusRing()
                    .font(.body)
                    .frame(minHeight: 140)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.theme(.separator)))
                Toggle(String(localized: "Create as draft", table: "UIGit", comment: "Toggle"), isOn: $model.isDraft)
                if model.pushRequirement != .none {
                    Toggle(pushLabel, isOn: $model.pushBeforeCreate)
                }
            }
            // Во время push и запроса форма заморожена: PR создаётся из того, что было на экране.
            .disabled(model.phase != .ready)
            Text(commitSummary).font(.caption).foregroundStyle(Color.theme(.textSecondary))
            if let failure = model.failure {
                Text(failure).foregroundStyle(Color.theme(.statusError)).textSelection(.enabled)
            } else if let problem = model.problem, model.phase == .ready {
                Text(problem).font(.caption).foregroundStyle(Color.theme(.statusWarning))
            }
            if case .working(let activity) = model.phase {
                HStack { ProgressView().controlSize(.small); Text(activity) }
                    .foregroundStyle(Color.theme(.textSecondary))
            }
            buttons(primary: model.canCreate ? String(localized: "Create \(model.kindName)", table: "UIGit", comment: "Sheet title or button; argument is Pull Request or Merge Request") : nil)
        }
    }

    private func created(_ pr: PullRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                pr.isDraft
                    ? String(localized: "\(abbreviation) #\(String(pr.number)) created as draft", table: "UIGit", comment: "Sheet result: PR or MR, its number")
                    : String(localized: "\(abbreviation) #\(String(pr.number)) created", table: "UIGit", comment: "Sheet result: PR or MR, its number"))
                .foregroundStyle(Color.theme(.statusSuccess))
            Text(pr.title).bold().foregroundStyle(Color.theme(.textPrimary))
            if let url = URL(string: pr.webURL) {
                Link(pr.webURL, destination: url)
            }
            Spacer()
            HStack {
                Spacer()
                if let url = URL(string: pr.webURL) {
                    Button(String(localized: "Open in Browser", table: "UIGit", comment: "Button")) { NSWorkspace.shared.open(url) }
                }
                Button(String(localized: "Done", table: "UIGit", comment: "Button"), action: close).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func buttons(primary: String?) -> some View {
        HStack {
            Spacer()
            Button(String(localized: "Cancel", table: "UIGit", comment: "Button"), action: close).keyboardShortcut(.cancelAction)
                .disabled(model.phase != .ready && !isTerminal)
            Button(primary ?? String(localized: "Create \(model.kindName)", table: "UIGit", comment: "Sheet title or button; argument is Pull Request or Merge Request")) { Task { await model.create() } }
                .keyboardShortcut(.defaultAction)
                .disabled(primary == nil)
        }
    }

    private var isTerminal: Bool {
        switch model.phase {
        case .loading, .unavailable: true
        default: false
        }
    }

    private var abbreviation: String { model.connection?.target.kind.pullRequestAbbreviation ?? "PR" }

    /// Ветки для выбора; ветка по умолчанию с хостинга может отсутствовать среди локальных remote-веток.
    private var targetChoices: [String] {
        model.targetBranches.contains(model.targetBranch) || model.targetBranch.isEmpty
            ? model.targetBranches : [model.targetBranch] + model.targetBranches
    }

    private var targetBinding: Binding<String> {
        Binding(get: { model.targetBranch }, set: { branch in Task { await model.selectTarget(branch) } })
    }

    private var pushLabel: String {
        switch model.pushRequirement {
        case .none: ""
        case .publish: String(localized: "Push \(model.sourceBranch) to \(model.remote?.name ?? "remote") first", table: "UIGit", comment: "Sheet hint: branch, remote")
        case .ahead(let count): count == 1
            ? String(localized: "Push 1 local commit first", table: "UIGit", comment: "Sheet hint, exactly one commit")
            : String(localized: "Push \(count) local commits first", table: "UIGit", comment: "Sheet hint, number of commits")
        }
    }

    private var commitSummary: String {
        let count = model.commits.count
        guard count > 0 else { return String(localized: "No commits ahead of \(model.targetBranch) are known locally", table: "UIGit", comment: "Sheet hint; argument is the target branch") }
        return count == 1
            ? String(localized: "1 commit ahead of \(model.remote?.name ?? "")/\(model.targetBranch)", table: "UIGit", comment: "Sheet hint, exactly one commit: remote, target branch")
            : String(localized: "\(count) commits ahead of \(model.remote?.name ?? "")/\(model.targetBranch)", table: "UIGit", comment: "Sheet hint: number of commits, remote, target branch")
    }
}
