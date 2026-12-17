import AppKit
import Core
import Observation
import SwiftUI

/// Модель попапа Go to Symbol (⌥⌘O): запрос и найденные определения.
@MainActor
@Observable
public final class SymbolSearchModel {
    public static let limit = 100

    public var query = ""
    public private(set) var matches: [SymbolMatch] = []
    public var selection = 0
    public private(set) var isSearching = false

    @ObservationIgnored private let index: SymbolIndex
    @ObservationIgnored private var generation = 0

    public init(index: SymbolIndex) {
        self.index = index
    }

    public var state: SymbolIndexState { index.state }

    public var selected: SymbolMatch? {
        matches.indices.contains(selection) ? matches[selection] : nil
    }

    /// Обновить результаты по `query`; пустой запрос — пустой список.
    public func search() async {
        generation += 1
        let current = generation
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            matches = []
            selection = 0
            isSearching = false
            return
        }
        isSearching = true
        let found = await index.searchSymbols(text, limit: Self.limit)
        guard current == generation else { return }
        matches = found
        selection = 0
        isSearching = false
    }

    public func moveSelection(by delta: Int) {
        guard !matches.isEmpty else { return }
        selection = min(max(selection + delta, 0), matches.count - 1)
    }

    public func reset() {
        generation += 1
        query = ""
        matches = []
        selection = 0
        isSearching = false
    }
}

/// Имя символа, разбитое на участки по совпавшим символам запроса.
enum SymbolNameText {
    struct Segment: Equatable {
        var text: String
        var isMatch: Bool
    }

    /// `offsets` — смещения совпавших символов в единицах UTF-16; соседние склеиваются.
    static func segments(_ name: String, matched offsets: [Int]) -> [Segment] {
        let units = Array(name.utf16)
        let marked = Set(offsets.filter { $0 >= 0 && $0 < units.count })
        var result: [Segment] = []
        var run: [UInt16] = []
        var runIsMatch = false
        func flush() {
            guard !run.isEmpty else { return }
            result.append(Segment(text: String(decoding: run, as: UTF16.self), isMatch: runIsMatch))
            run = []
        }
        for (position, unit) in units.enumerated() {
            let isMatch = marked.contains(position)
            if isMatch != runIsMatch { flush() }
            runIsMatch = isMatch
            run.append(unit)
        }
        flush()
        return result
    }
}

extension SymbolKind {
    /// SF Symbol вида символа в списке.
    var symbolName: String {
        switch self {
        case .class: "c.square"
        case .interface: "i.square"
        case .trait: "t.square"
        case .enum: "e.square"
        case .function: "f.square"
        case .method: "m.square"
        case .property: "p.square"
        case .constant: "k.square"
        case .variable: "v.square"
        case .namespace: "n.square"
        case .type: "t.square"
        }
    }
}

struct SymbolSearchView: View {
    @Bindable var model: SymbolSearchModel
    let onOpen: (SymbolMatch) -> Void
    let onClose: () -> Void
    @FocusState private var queryFocused: Bool

    static let typingDelay: Duration = .milliseconds(80)

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
            results
        }
        .frame(width: 620, height: 420)
        .background(Color.theme(.panelBackground))
        .onAppear { queryFocused = true }
        .task(id: model.query) {
            try? await Task.sleep(for: Self.typingDelay)
            guard !Task.isCancelled else { return }
            await model.search()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Go to Symbol", tableName: "UIWorkspace").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.theme(.textPrimary))
                Spacer()
                if model.isSearching { ProgressView().controlSize(.small) }
                Text(stateText).font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.theme(.textSecondary))
                TextField(String(localized: "Type symbol name", table: "UIWorkspace", comment: "Search field placeholder"), text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.theme(.textPrimary))
                    .noFocusRing()
                    .focused($queryFocused)
                    .onSubmit { if let match = model.selected { onOpen(match) } }
                    .onKeyPress(.upArrow) {
                        model.moveSelection(by: -1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        model.moveSelection(by: 1)
                        return .handled
                    }
                    .onKeyPress(.pageUp) {
                        model.moveSelection(by: -10)
                        return .handled
                    }
                    .onKeyPress(.pageDown) {
                        model.moveSelection(by: 10)
                        return .handled
                    }
                    .onExitCommand(perform: onClose)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var stateText: String {
        switch model.state {
        case .indexing(let done, let total):
            total > 0 ? String(localized: "Indexing \(done)/\(total) — results may be incomplete", table: "UIWorkspace", comment: "Symbol search footer, progress done/total") : String(localized: "Indexing — results may be incomplete", table: "UIWorkspace", comment: "Symbol search footer")
        case .failed: String(localized: "Index unavailable", table: "UIWorkspace", comment: "Symbol search footer")
        case .idle: String(localized: "Index is not running", table: "UIWorkspace", comment: "Symbol search footer")
        case .ready: model.matches.isEmpty ? "" : "\(model.matches.count)"
        }
    }

    @ViewBuilder private var results: some View {
        if model.matches.isEmpty {
            Text(emptyText).font(.system(size: 12)).foregroundStyle(Color.theme(.textDisabled))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.matches.enumerated()), id: \.offset) { offset, match in
                            HoverRow(isSelected: offset == model.selection) { _ in row(match) }
                                .id(offset)
                                .onTapGesture { onOpen(match) }
                        }
                    }
                }
                .onChange(of: model.selection) { _, selection in proxy.scrollTo(selection) }
            }
        }
    }

    private var emptyText: String {
        if model.query.trimmingCharacters(in: .whitespaces).isEmpty { return String(localized: "Type a class, function or constant name", table: "UIWorkspace", comment: "Symbol search empty state") }
        return model.isSearching ? String(localized: "Searching…", table: "UIWorkspace", comment: "Search in progress") : String(localized: "Nothing found", table: "UIWorkspace", comment: "Empty search results")
    }

    private func row(_ match: SymbolMatch) -> some View {
        let symbol = match.symbol
        return HStack(spacing: 8) {
            Image(systemName: symbol.kind.symbolName).font(.system(size: 12))
                .foregroundStyle(Color.theme(.textSecondary))
            Text(styledName(match)).font(.system(size: 13)).lineLimit(1)
            if let container = symbol.container {
                Text(container).font(.system(size: 12)).foregroundStyle(Color.theme(.textSecondary)).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("\(symbol.path.rawValue):\(symbol.line)").font(.system(size: 12))
                .foregroundStyle(Color.theme(.textSecondary)).lineLimit(1).truncationMode(.head)
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
    }

    private func styledName(_ match: SymbolMatch) -> AttributedString {
        var result = AttributedString()
        for segment in SymbolNameText.segments(match.symbol.name, matched: match.matchedOffsets) {
            var part = AttributedString(segment.text)
            part.foregroundColor = Color.theme(segment.isMatch ? .accent : .textPrimary)
            if segment.isMatch { part.font = .system(size: 13, weight: .bold) }
            result += part
        }
        return result
    }
}

/// Плавающая панель Go to Symbol над окном проекта; закрывается по Esc, выбору и потере фокуса.
@MainActor
final class SymbolSearchPopup: NSObject, NSWindowDelegate {
    let model: SymbolSearchModel
    private weak var owner: MainWindowController?
    private let open: @MainActor (SymbolOccurrence) -> Void
    private var panel: FileSearchPanel?

    init(model: SymbolSearchModel, owner: MainWindowController, open: @escaping @MainActor (SymbolOccurrence) -> Void) {
        self.model = model
        self.owner = owner
        self.open = open
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        if !isVisible { model.reset() }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard let parent = owner?.window else { return }
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        let frame = parent.frame
        let size = panel.frame.size
        panel.setFrameOrigin(
            NSPoint(
                x: frame.midX - size.width / 2,
                y: frame.maxY - size.height - min(120, max(frame.height - size.height, 0) / 3)))
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let panel, panel.isVisible || panel.parent != nil else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func choose(_ match: SymbolMatch) {
        close()
        owner?.window?.makeKeyAndOrderFront(nil)
        open(match.symbol)
    }

    private func makePanel() -> FileSearchPanel {
        let view = SymbolSearchView(
            model: model, onOpen: { [weak self] in self?.choose($0) }, onClose: { [weak self] in self?.close() })
        let hosting = NSHostingView(rootView: view)
        let panel = FileSearchPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.contentView = hosting
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        return panel
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}
