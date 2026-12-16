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
        .dropDestination(for: URL.self) { urls, _ in model.onDrop(urls) }
        .sheet(isPresented: $model.isCloneSheetPresented) {
            CloneSheet(model: model)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.name).font(.title2.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text(product.version).font(.caption).foregroundStyle(Color.theme(.textSecondary))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Button("Open…", systemImage: "folder", action: model.onOpen)
                Button("Clone Repository…", systemImage: "square.and.arrow.down") {
                    model.isCloneSheetPresented = true
                }
                .disabled(model.isCloning)
            }
            .buttonStyle(.hoverText)
            // Метки остаются на одной линии с шапкой: подсветка выходит за них на свой отступ.
            .padding(.horizontal, -IconButtonMetrics.textHorizontalPadding)
            Spacer()
            if model.isCloning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Cloning…").font(.caption).foregroundStyle(Color.theme(.textSecondary))
                }
            }
        }
        .padding(20)
        .frame(width: 250, alignment: .leading)
    }

    @ViewBuilder
    private var recentList: some View {
        if model.recent.isEmpty {
            Text("No recent projects")
                .foregroundStyle(Color.theme(.textSecondary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(model.recent, id: \.self, selection: $selection) { project in
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.body.weight(.medium))
                    Text(project.path).font(.caption).foregroundStyle(Color.theme(.textSecondary))
                        .lineLimit(1).truncationMode(.middle)
                }
                .padding(.vertical, 2)
                .hoverListRow(isSelected: selection == project)
            }
            .contextMenu(forSelectionType: ProjectLocation.self) { projects in
                if let project = projects.first {
                    Button("Open") { model.onOpenRecent(project) }
                    Button("Remove from Recent Projects") { model.onRemoveRecent(project) }
                }
            } primaryAction: { projects in
                // Двойной щелчок или Return открывает проект.
                if let project = projects.first { model.onOpenRecent(project) }
            }
        }
    }
}

private struct CloneSheet: View {
    @Bindable var model: WelcomeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("URL:", text: $model.cloneURL, prompt: Text("https://host/owner/repo.git"))
                .noFocusRing()
            LabeledContent("Directory:") {
                HStack {
                    Text(model.cloneParent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…", action: chooseParent)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Clone") {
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
