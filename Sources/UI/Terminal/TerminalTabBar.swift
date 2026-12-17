import AppKit
import Core
import SwiftUI

/// Полоса вкладок терминала: вкладки с кнопкой закрытия и «+» для новой.
@MainActor
final class TerminalTabBar: NSView {
    static let height: CGFloat = 30

    var onSelect: (TerminalTabID) -> Void = { _ in }
    var onClose: (TerminalTabID) -> Void = { _ in }
    var onNew: () -> Void = {}
    private let host = NSHostingView(rootView: TerminalTabStrip(tabs: TerminalTabs(), actions: .none))

    override init(frame: NSRect) {
        super.init(frame: frame)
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

    func show(_ tabs: TerminalTabs) {
        let actions = TerminalTabStrip.Actions(
            select: { [weak self] in self?.onSelect($0) },
            close: { [weak self] in self?.onClose($0) },
            new: { [weak self] in self?.onNew() })
        host.rootView = TerminalTabStrip(tabs: tabs, actions: actions)
    }
}

struct TerminalTabStrip: View {
    struct Actions {
        var select: (TerminalTabID) -> Void
        var close: (TerminalTabID) -> Void
        var new: () -> Void

        static var none: Actions { Actions(select: { _ in }, close: { _ in }, new: {}) }
    }

    let tabs: TerminalTabs
    let actions: Actions

    var body: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(tabs.tabs) { tab in
                        TerminalTabItem(
                            title: tab.title, isSelected: tab.id == tabs.selectedID,
                            select: { actions.select(tab.id) }, close: { actions.close(tab.id) })
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Button(action: actions.new) {
                Image(systemName: "plus")
                    .font(.system(size: 12))
            }
            .buttonStyle(.icon)
            .foregroundStyle(Color.theme(.textSecondary))
            .help(String(localized: "New Tab", table: "UIWorkspace", comment: "Tooltip"))
            .accessibilityLabel(String(localized: "New Terminal Tab", table: "UIWorkspace", comment: "Accessibility label"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: TerminalTabBar.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
        }
    }
}

private struct TerminalTabItem: View {
    let title: String
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HoverRow(isSelected: isSelected, idle: .panelBackground, selected: .selectionInactiveBackground, cornerRadius: 5) { isHovering in
            item(isHovering: isHovering)
        }
        .onTapGesture(perform: select)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func item(isHovering: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(isSelected ? .textPrimary : .textSecondary))
                .lineLimit(1)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.icon(.square(18)))
            .foregroundStyle(Color.theme(.textSecondary))
            .opacity(isSelected || isHovering ? 1 : 0)
            .help(String(localized: "Close Tab", table: "UIWorkspace", comment: "Tooltip"))
            .accessibilityLabel(String(localized: "Close \(title)", table: "UIWorkspace", comment: "Accessibility label; %@ is a tab title"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: TerminalTabBar.height - 6)
    }
}

/// Все вкладки закрыты: подсказка и кнопка новой вкладки.
@MainActor
final class TerminalEmptyStateView: NSView {
    var onNew: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        let host = NSHostingView(rootView: EmptyState(new: { [weak self] in self?.onNew() }))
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

    private struct EmptyState: View {
        let new: () -> Void

        var body: some View {
            VStack(spacing: 8) {
                Text("No terminal sessions", tableName: "UIWorkspace")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.theme(.textSecondary))
                Button(String(localized: "New Terminal", table: "UIWorkspace", comment: "Button"), action: new)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.theme(.editorBackground))
        }
    }
}
