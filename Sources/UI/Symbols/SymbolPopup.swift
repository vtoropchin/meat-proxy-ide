import AppKit
import Core
import Observation
import SwiftUI

/// Что показать в попапе у курсора: выбор объявления или использования (⌘B на определении).
public struct SymbolPopupRequest: Sendable {
    public enum Mode: Equatable, Sendable {
        case declarations, usages
    }

    public var mode: Mode
    public var title: String
    public var rows: [UsagesModel.Row]
    /// Экранная точка: левый верхний угол попапа; `nil` — у указателя мыши.
    public var anchor: NSPoint?

    public init(mode: Mode, title: String, rows: [UsagesModel.Row], anchor: NSPoint?) {
        self.mode = mode
        self.title = title
        self.rows = rows
        self.anchor = anchor
    }

    private static func kindTitle(_ kind: SymbolKind) -> String {
        switch kind {
        case .class: String(localized: "Class", table: "UIWorkspace", comment: "Symbol kind")
        case .interface: String(localized: "Interface", table: "UIWorkspace", comment: "Symbol kind")
        case .trait: String(localized: "Trait", table: "UIWorkspace", comment: "Symbol kind")
        case .enum: String(localized: "Enum", table: "UIWorkspace", comment: "Symbol kind")
        case .function: String(localized: "Function", table: "UIWorkspace", comment: "Symbol kind")
        case .method: String(localized: "Method", table: "UIWorkspace", comment: "Symbol kind")
        case .property: String(localized: "Property", table: "UIWorkspace", comment: "Symbol kind")
        case .constant: String(localized: "Constant", table: "UIWorkspace", comment: "Symbol kind")
        case .variable: String(localized: "Variable", table: "UIWorkspace", comment: "Symbol kind")
        case .namespace: String(localized: "Namespace", table: "UIWorkspace", comment: "Symbol kind")
        case .type: String(localized: "Type", table: "UIWorkspace", comment: "Symbol kind")
        }
    }

    /// Заголовок использований: «Method Route.get».
    static func usagesTitle(of definition: SymbolOccurrence) -> String {
        let kind = kindTitle(definition.kind)
        let container = definition.container.map { "\($0)." } ?? ""
        return "\(kind) \(container)\(definition.name)"
    }
}

/// Ответ попапа.
public enum SymbolPopupChoice: Equatable, Sendable {
    case open(SymbolOccurrence)
    /// Перенести использования в панель Usages.
    case showInPanel
    case cancelled
}

/// Модель попапа: строки, фильтр (ввод текста) и выбранная строка.
@MainActor
@Observable
final class SymbolPopupModel {
    let request: SymbolPopupRequest
    var filter = "" {
        didSet { selection = 0 }
    }
    var selection = 0

    init(request: SymbolPopupRequest) {
        self.request = request
    }

    /// Строки, в пути или тексте которых есть фильтр (без учёта регистра).
    var rows: [UsagesModel.Row] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return request.rows }
        return request.rows.filter {
            $0.occurrence.path.rawValue.localizedCaseInsensitiveContains(query)
                || $0.line.text.localizedCaseInsensitiveContains(query)
        }
    }

    var selected: UsagesModel.Row? {
        let rows = rows
        return rows.indices.contains(selection) ? rows[selection] : nil
    }

    func moveSelection(by delta: Int) {
        let count = rows.count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    var countText: String {
        let count = request.rows.count
        switch request.mode {
        case .usages: return count == 1 ? String(localized: "1 usage", table: "UIWorkspace", comment: "Popup counter, exactly one") : String(localized: "\(count) usages", table: "UIWorkspace", comment: "Popup counter")
        case .declarations: return String(localized: "\(count) declarations", table: "UIWorkspace", comment: "Popup counter")
        }
    }
}

/// Строка кода с подсветкой и жирным именем символа.
enum SymbolCodeText {
    struct Piece: Equatable {
        var text: String
        var kind: SyntaxKind?
        var isMatch: Bool
    }

    /// Участки строки по границам раскраски и имени.
    static func pieces(_ line: SymbolPreviewLine) -> [Piece] {
        let units = Array(line.text.utf16)
        guard !units.isEmpty else { return [] }
        var cuts: Set<Int> = [0, units.count]
        for span in line.spans {
            cuts.insert(min(max(span.range.lowerBound, 0), units.count))
            cuts.insert(min(max(span.range.upperBound, 0), units.count))
        }
        if let match = line.match {
            cuts.insert(min(match.lowerBound, units.count))
            cuts.insert(min(match.upperBound, units.count))
        }
        let bounds = cuts.sorted()
        var result: [Piece] = []
        for (lower, upper) in zip(bounds, bounds.dropFirst()) where lower < upper {
            let kind = line.spans.last { $0.range.lowerBound <= lower && upper <= $0.range.upperBound }?.kind
            let isMatch = line.match.map { $0.lowerBound <= lower && upper <= $0.upperBound } ?? false
            let text = String(decoding: units[lower ..< upper], as: UTF16.self)
            if let last = result.last, last.kind == kind, last.isMatch == isMatch {
                result[result.count - 1].text += text
            } else {
                result.append(Piece(text: text, kind: kind, isMatch: isMatch))
            }
        }
        return result
    }

    static func attributed(_ line: SymbolPreviewLine, size: CGFloat) -> AttributedString {
        var result = AttributedString()
        for piece in pieces(line) {
            var part = AttributedString(piece.text)
            part.foregroundColor = Color.theme(piece.kind?.themeToken ?? .syntaxPlain)
            part.font = .system(size: size, weight: piece.isMatch ? .bold : .regular, design: .monospaced)
            result += part
        }
        return result
    }
}

/// Короткий путь для строки списка: последние две части, остальное — «…/».
enum SymbolPathText {
    static func short(_ path: RepoPath) -> String {
        let parts = path.rawValue.split(separator: "/")
        guard parts.count > 2 else { return path.rawValue }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }
}

struct SymbolPopupView: View {
    @Bindable var model: SymbolPopupModel
    let onChoose: (SymbolPopupChoice) -> Void
    @FocusState private var filterFocused: Bool

    static let rowHeight: CGFloat = 22
    static let visibleRows = 15
    static let width: CGFloat = 760

    static func height(rows: Int) -> CGFloat {
        CGFloat(min(max(rows, 1), visibleRows)) * rowHeight + 32 + 30 + 26 + 2
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            filterField
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
            list
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
            footer
        }
        .frame(width: Self.width, height: Self.height(rows: model.request.rows.count))
        .background(Color.theme(.panelBackground))
        .onAppear { filterFocused = true }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(model.request.title).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.theme(.textPrimary)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(model.countText).font(.system(size: 12)).foregroundStyle(Color.theme(.textSecondary))
            if model.request.mode == .usages {
                Button { onChoose(.showInPanel) } label: {
                    Image(systemName: "rectangle.bottomhalf.inset.filled").font(.system(size: 12))
                }
                .buttonStyle(.icon)
                .foregroundStyle(Color.theme(.textSecondary))
                .help(String(localized: "Open in Usages panel", table: "UIWorkspace", comment: "Popup button"))
                .accessibilityLabel(String(localized: "Open in Usages panel", table: "UIWorkspace", comment: "Popup button"))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11))
                .foregroundStyle(Color.theme(.textSecondary))
            TextField(String(localized: "Type to filter", table: "UIWorkspace", comment: "Search field placeholder"), text: $model.filter)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(.textPrimary))
                .noFocusRing()
                .focused($filterFocused)
                .onSubmit { if let row = model.selected { onChoose(.open(row.occurrence)) } }
                .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
                .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
                .onKeyPress(.pageUp) { model.moveSelection(by: -10); return .handled }
                .onKeyPress(.pageDown) { model.moveSelection(by: 10); return .handled }
                .onExitCommand { onChoose(.cancelled) }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    @ViewBuilder private var list: some View {
        let rows = model.rows
        if rows.isEmpty {
            Text("Nothing matches", tableName: "UIWorkspace").font(.system(size: 12)).foregroundStyle(Color.theme(.textDisabled))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { offset, row in
                            HoverRow(isSelected: offset == model.selection) { _ in rowView(row) }
                                .id(offset)
                                .onTapGesture { onChoose(.open(row.occurrence)) }
                        }
                    }
                }
                .onChange(of: model.selection) { _, selection in proxy.scrollTo(selection) }
            }
        }
    }

    private func rowView(_ row: UsagesModel.Row) -> some View {
        HStack(spacing: 10) {
            Text(SymbolPathText.short(row.occurrence.path)).font(.system(size: 12))
                .foregroundStyle(Color.theme(.textPrimary)).lineLimit(1).truncationMode(.head)
                .frame(width: 230, alignment: .leading)
            Text("\(row.occurrence.line)").font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.theme(.textSecondary)).frame(width: 40, alignment: .trailing)
            Text(SymbolCodeText.attributed(row.line, size: 12)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
    }

    private var footer: some View {
        HStack {
            Text(model.selected.map { "\($0.occurrence.path.rawValue):\($0.occurrence.line)" } ?? "")
                .font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
                .lineLimit(1).truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
    }
}

/// Попап списка символов у курсора: одна плавающая панель на приложение. Новый показ закрывает
/// прежний (он отвечает `.cancelled`); закрывается по Esc, выбору и потере фокуса.
@MainActor
public final class SymbolPopup: NSObject, NSWindowDelegate {
    private static var current: SymbolPopup?

    private let panel: FileSearchPanel
    private weak var owner: NSWindow?
    private var continuation: CheckedContinuation<SymbolPopupChoice, Never>?

    /// Показать попап над окном `window` (где была команда) и дождаться выбора. Пока искали,
    /// пользователь ушёл в другое окно — попап не показывается (`.cancelled`).
    public static func present(_ request: SymbolPopupRequest, in window: NSWindow?) async -> SymbolPopupChoice {
        current?.finish(.cancelled)
        if let window, !window.isKeyWindow { return .cancelled }
        let popup = SymbolPopup(request: request, owner: window ?? NSApp.keyWindow ?? NSApp.mainWindow)
        current = popup
        return await withCheckedContinuation { continuation in
            popup.continuation = continuation
            popup.show(at: request.anchor ?? NSEvent.mouseLocation)
        }
    }

    private init(request: SymbolPopupRequest, owner: NSWindow?) {
        self.owner = owner
        panel = FileSearchPanel(
            contentRect: NSRect(
                x: 0, y: 0, width: SymbolPopupView.width, height: SymbolPopupView.height(rows: request.rows.count)),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        let model = SymbolPopupModel(request: request)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.contentView = NSHostingView(
            rootView: SymbolPopupView(model: model, onChoose: { [weak self] in self?.finish($0) }))
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.finish(.cancelled) }
    }

    /// Левый верхний угол — в `point`, попап целиком на экране точки.
    static func frame(size: NSSize, topLeft point: NSPoint, screen: NSRect) -> NSRect {
        var origin = NSPoint(x: point.x, y: point.y - size.height)
        if origin.x + size.width > screen.maxX { origin.x = screen.maxX - size.width }
        if origin.x < screen.minX { origin.x = screen.minX }
        // Не помещается ниже строки — над ней.
        if origin.y < screen.minY { origin.y = min(point.y + 20, screen.maxY - size.height) }
        return NSRect(origin: origin, size: size)
    }

    private func show(at point: NSPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 10_000, height: 10_000)
        panel.setFrame(Self.frame(size: panel.frame.size, topLeft: point, screen: visible), display: false)
        owner?.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    private func finish(_ choice: SymbolPopupChoice) {
        guard let continuation else { return }
        self.continuation = nil
        if Self.current === self { Self.current = nil }
        panel.delegate = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if choice != .cancelled { owner?.makeKeyAndOrderFront(nil) }
        continuation.resume(returning: choice)
    }

    public func windowDidResignKey(_ notification: Notification) {
        finish(.cancelled)
    }
}
