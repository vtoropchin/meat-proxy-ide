import Core
import SwiftUI

/// Уведомление над редактором: открытый файл с несохранёнными правками изменён или удалён
/// вне приложения. Выбор пользователя уходит в `OpenFilesMonitor.resolve`.
public struct ExternalChangeBanner: View {
    let conflict: OpenFileConflict
    let resolve: (ConflictResolution) -> Void

    public init(conflict: OpenFileConflict, resolve: @escaping (ConflictResolution) -> Void) {
        self.conflict = conflict
        self.resolve = resolve
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.theme(.statusWarning))
            Text(Self.message(for: conflict))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(Self.reloadTitle(for: conflict)) { resolve(.reload) }
            Button(String(localized: "Keep Mine", table: "UIWorkspace", comment: "External change banner button")) { resolve(.keepMine) }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) {
            Color.theme(.separator).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
    }

    static func message(for conflict: OpenFileConflict) -> String {
        switch conflict.kind {
        case .modified:
            String(localized: "“\(conflict.path.fileName)” was changed on disk, and the editor has unsaved changes.", table: "UIWorkspace", comment: "External change banner; %@ is a file name")
        case .deleted:
            String(localized: "“\(conflict.path.fileName)” was deleted from disk, and the editor has unsaved changes.", table: "UIWorkspace", comment: "External change banner; %@ is a file name")
        }
    }

    static func reloadTitle(for conflict: OpenFileConflict) -> String {
        switch conflict.kind {
        case .modified: String(localized: "Reload", table: "UIWorkspace", comment: "External change banner button")
        case .deleted: String(localized: "Close Without Saving", table: "UIWorkspace", comment: "External change banner button")
        }
    }
}
