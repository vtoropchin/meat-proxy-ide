import AppKit
import Core
import Observation
import SwiftUI

/// Состояние Welcome-окна. Меняет его `WindowManager`, действия уходят в замыкания.
@MainActor
@Observable
final class WelcomeModel {
    var recent: [ProjectLocation] = []
    var isCloning = false
    var cloneURL = ""
    var cloneParent: String = FileManager.default.homeDirectoryForCurrentUser.path
    var isCloneSheetPresented = false

    @ObservationIgnored var onOpen: () -> Void = {}
    @ObservationIgnored var onOpenRecent: (ProjectLocation) -> Void = { _ in }
    @ObservationIgnored var onRemoveRecent: (ProjectLocation) -> Void = { _ in }
    @ObservationIgnored var onClone: (CloneRequest) -> Void = { _ in }
    @ObservationIgnored var onDrop: ([URL]) -> Bool = { _ in false }
}

struct WelcomeView: View {
    @Bindable var model: WelcomeModel
    let product: ProductInfo
    var icon: NSImage = NSApplication.shared.applicationIconImage
    @State private var selection: ProjectLocation?
    @FocusState private var listFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            recentList
        }
        .frame(minWidth: 640, minHeight: 400)
        .foregroundStyle(Color.theme(.textPrimary))
        .background(Color.theme(.windowBackground))
        // Папка из Finder открывается как проект.
        .dropDestination(for: URL.self) { urls, _ in _ = model.onDrop(urls) }
        .sheet(isPresented: $model.isCloneSheetPresented) {
            CloneSheet(model: model)
        }
    }

    private static let iconSize: CGFloat = 56
    /// Доля прозрачного поля в иконке приложения (`Support/AppIcon.svg`: тело 824 из 1024 со сдвигом 100).
    private static let iconTransparentMargin: CGFloat = 100.0 / 1024.0

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    // В иконке приложения прозрачное поле 100/1024 со всех сторон: обрезаем его,
                    // чтобы видимая плитка стояла на левом краю колонки вместе со значками строк.
                    .padding(-Self.iconSize * Self.iconTransparentMargin)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.name).font(.title2.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text(product.version).font(.caption).foregroundStyle(Color.theme(.textSecondary))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Button(String(localized: "Open…", table: "UIWorkspace", comment: "Welcome button"), systemImage: "folder", action: model.onOpen)
                Button(String(localized: "Clone Repository…", table: "UIWorkspace", comment: "Welcome button"), systemImage: "arrow.down.circle") {
                    model.isCloneSheetPresented = true
                }
                .disabled(model.isCloning)
            }
            .buttonStyle(.sidebarRow)
            // Значки остаются на одной линии с шапкой: подсветка выходит за них на свой отступ.
            .padding(.horizontal, -SidebarRowMetrics.horizontalPadding)
            Spacer()
            if model.isCloning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Cloning…", tableName: "UIWorkspace").font(.caption).foregroundStyle(Color.theme(.textSecondary))
                }
            }
        }
        .padding(20)
        .frame(width: 250, alignment: .leading)
    }

    @ViewBuilder
    private var recentList: some View {
        if model.recent.isEmpty {
            Text("No recent projects", tableName: "UIWorkspace")
                .foregroundStyle(Color.theme(.textSecondary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Свой список вместо `List`: выделение `List` рисует система (синим), а выбранная строка
            // здесь выглядит как строка под курсором — фон `hoverBackground` на всю ширину.
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.recent, id: \.self) { project in
                        recentRow(project)
                    }
                }
                .padding(.vertical, 6)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.upArrow) { moveSelection(by: -1) }
            .onKeyPress(.downArrow) { moveSelection(by: 1) }
            .onKeyPress(.return) {
                // Return открывает выбранный проект.
                guard let selection else { return .ignored }
                model.onOpenRecent(selection)
                return .handled
            }
            .onKeyPress(keys: Self.removeKeys) { press in
                guard Self.isRemoveKey(press.key, modifiers: press.modifiers),
                      let selection, model.recent.contains(selection) else { return .ignored }
                remove(selection)
                return .handled
            }
        }
    }

    /// ⌫ приходит как \u{7F} (`KeyEquivalent.delete` — \u{08}), ⌦ — `deleteForward`.
    private static let removeKeys: Set<SwiftUI.KeyEquivalent> = [.delete, "\u{7F}", .deleteForward]

    static func isRemoveKey(_ key: SwiftUI.KeyEquivalent, modifiers: SwiftUI.EventModifiers) -> Bool {
        removeKeys.contains(key) && modifiers.isDisjoint(with: [.command, .option, .control, .shift])
    }

    private func recentRow(_ project: ProjectLocation) -> some View {
        let isSelected = selection == project
        return HoverRow(isSelected: isSelected, selected: .hoverBackground) { isHovered in
            HStack(spacing: 4) {
                // Жесты строки висят на подписи, а не на всей строке: щелчок по кнопке
                // не выбирает строку и не считается половиной двойного щелчка.
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.body.weight(.medium))
                    Text(project.path).font(.caption).foregroundStyle(Color.theme(.textSecondary))
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                // Двойной щелчок открывает проект; одиночный только выбирает строку без задержки.
                .onTapGesture(count: 2) { model.onOpenRecent(project) }
                .simultaneousGesture(TapGesture().onEnded {
                    selection = project
                    listFocused = true
                })
                rowButtons(project, visible: isHovered || isSelected)
            }
            .padding(.trailing, 12)
        }
        .contextMenu {
            Button(String(localized: "Open", table: "UIWorkspace", comment: "Open a recent project")) { model.onOpenRecent(project) }
            Button(String(localized: "Remove from Recent Projects", table: "UIWorkspace", comment: "Welcome recent project action")) { remove(project) }
        }
    }

    /// Скрытые кнопки сохраняют своё место, чтобы строка не прыгала при наведении.
    private func rowButtons(_ project: ProjectLocation, visible: Bool) -> some View {
        HStack(spacing: 2) {
            Button { model.onOpenRecent(project) } label: {
                Image(systemName: "arrow.right.circle")
            }
            .help(String(localized: "Open", table: "UIWorkspace", comment: "Open a recent project"))
            .accessibilityLabel(String(localized: "Open", table: "UIWorkspace", comment: "Open a recent project"))
            Button {
                remove(project)
                listFocused = true
            } label: {
                Image(systemName: "xmark")
            }
            .help(String(localized: "Remove from Recent Projects", table: "UIWorkspace", comment: "Welcome recent project action"))
            .accessibilityLabel(String(localized: "Remove from Recent Projects", table: "UIWorkspace", comment: "Welcome recent project action"))
        }
        .buttonStyle(.icon)
        .foregroundStyle(Color.theme(.textSecondary))
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }

    private func remove(_ project: ProjectLocation) {
        selection = RecentProjectsSelection.after(removing: project, from: model.recent, selection: selection)
        model.onRemoveRecent(project)
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        let recent = model.recent
        guard !recent.isEmpty else { return .ignored }
        let current = selection.flatMap { recent.firstIndex(of: $0) }
        let index = current.map { min(max($0 + step, 0), recent.count - 1) } ?? (step > 0 ? 0 : recent.count - 1)
        selection = recent[index]
        return .handled
    }
}

private struct CloneSheet: View {
    @Bindable var model: WelcomeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField(String(localized: "URL:", table: "UIWorkspace", comment: "Clone sheet field label"), text: $model.cloneURL, prompt: Text(verbatim: "https://host/owner/repo.git"))
                .noFocusRing()
            LabeledContent(String(localized: "Directory:", table: "UIWorkspace", comment: "Clone sheet field label")) {
                HStack {
                    Text(model.cloneParent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(String(localized: "Choose…", table: "UIWorkspace", comment: "Button"), action: chooseParent)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Cancel", table: "UIWorkspace", comment: "Button")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Clone", table: "UIWorkspace", comment: "Button")) {
                    model.onClone(CloneRequest(remoteURL: model.cloneURL, parentDirectory: model.cloneParent))
                    dismiss()
                }
                .disabled(model.cloneURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: model.cloneParent)
        if panel.runModal() == .OK, let url = panel.url {
            model.cloneParent = url.path
        }
    }
}
