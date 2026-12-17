import AppKit
import Core
import SwiftUI

// Команды навигации по символам (docs/commands.md): Go to Declaration ⌘B и Find Usages ⌥F7 —
// действия цепочки ответчиков редактора (доступны с фокусом в тексте вкладки и индексом
// символов), Go to Symbol ⌥⌘O — команда окна проекта. Регистрирует Main в слоте «Индекс символов».

extension CommandID {
    public static let goToDeclaration: CommandID = "goToDeclaration"
    public static let findUsages: CommandID = "findUsages"
    public static let goToSymbol: CommandID = "goToSymbol"
    public static let rebuildSymbolIndex: CommandID = "rebuildSymbolIndex"
}

extension Command {
    public static var symbolNavigationCommands: [Command] {
        [
            Command(
                spec: CommandSpec(
                    id: .goToDeclaration, title: String(localized: "Go to Declaration or Usages", table: "UIWorkspace", comment: "Menu command"),
                    menu: MenuPlacement(.navigate, group: 2, order: 100), defaultShortcut: .stroke("b", [.command])),
                action: .responder(#selector(EditorPane.editorGoToDeclaration(_:)))),
            Command(
                spec: CommandSpec(
                    id: .findUsages, title: String(localized: "Find Usages", table: "UIWorkspace", comment: "Menu command"),
                    menu: MenuPlacement(.navigate, group: 2, order: 200), defaultShortcut: .stroke(.function(7), [.option])),
                action: .responder(#selector(EditorPane.editorFindUsages(_:)))),
            Command(
                id: .goToSymbol, title: String(localized: "Go to Symbol…", table: "UIWorkspace", comment: "Menu command"), menu: MenuPlacement(.navigate, group: 2, order: 300),
                shortcut: .stroke("o", [.command, .option]),
                isEnabled: { $0.projectWindow?.context.symbols != nil },
                perform: { $0.projectWindow?.showGoToSymbol() }),
            Command(
                id: .rebuildSymbolIndex, title: String(localized: "Rebuild Symbol Index", table: "UIWorkspace", comment: "Menu command"), menu: MenuPlacement(.navigate, group: 2, order: 400),
                isEnabled: { $0.projectWindow?.context.symbols != nil },
                perform: { $0.projectWindow?.context.symbols?.rebuild() }),
        ]
    }
}

/// Строка статус-бара: ход индексации символов и короткое сообщение навигации.
struct SymbolIndexStatusView: View {
    let index: SymbolIndex
    let navigation: SymbolNavigation?

    var body: some View {
        HStack(spacing: 6) {
            if let message = navigation?.message { Text(message) }
            switch index.state {
            case .indexing(let done, let total):
                ProgressView().controlSize(.mini)
                Text(total > 0 ? String(localized: "Indexing symbols \(done)/\(total)", table: "UIWorkspace", comment: "Status bar, progress done/total") : String(localized: "Indexing symbols…", table: "UIWorkspace", comment: "Status bar"))
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.theme(.statusWarning))
                Text("Symbol index failed", tableName: "UIWorkspace").help(reason)
            case .idle, .ready:
                EmptyView()
            }
        }
    }
}
