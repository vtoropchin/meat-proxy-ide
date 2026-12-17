import Core
import SwiftUI

/// Строка результата: имя файла и каталог, совпавшие символы подсвечены.
struct FileSearchRowText {
    let name: AttributedString
    let directory: AttributedString

    init(_ match: FileMatch) {
        let text = match.path.rawValue
        let utf8 = text.utf8
        let nameIndex =
            String.Index(utf8.index(utf8.startIndex, offsetBy: min(match.fileNameOffset, utf8.count)), within: text)
            ?? text.startIndex
        let highlights = match.highlightRanges
        name = Self.attributed(text, nameIndex ..< text.endIndex, highlights)
        // Каталог без завершающего «/».
        let directoryEnd = nameIndex > text.startIndex ? text.index(before: nameIndex) : nameIndex
        directory = Self.attributed(text, text.startIndex ..< directoryEnd, highlights)
    }

    /// Участок `range` строки `text`; пересечения с `highlights` помечены `isHighlighted`.
    private static func attributed(
        _ text: String, _ range: Range<String.Index>, _ highlights: [Range<String.Index>]
    ) -> AttributedString {
        var result = AttributedString()
        var cursor = range.lowerBound
        for highlight in highlights {
            let lower = max(highlight.lowerBound, range.lowerBound)
            let upper = min(highlight.upperBound, range.upperBound)
            guard lower < upper else { continue }
            if cursor < lower { result += AttributedString(text[cursor ..< lower]) }
            var marked = AttributedString(text[lower ..< upper])
            marked.isHighlighted = true
            result += marked
            cursor = upper
        }
        if cursor < range.upperBound { result += AttributedString(text[cursor ..< range.upperBound]) }
        return result
    }

    /// Подсвеченные участки текста (для тестов).
    static func highlightedRuns(_ string: AttributedString) -> [String] {
        string.runs.compactMap { run in
            run.isHighlighted == true ? String(string[run.range].characters) : nil
        }
    }
}

/// Признак подсвеченного совпадения; цвет задаёт вью.
enum FileSearchHighlightAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "MeatProxyIDE.fileSearchHighlight"
}

extension AttributeScopes {
    struct FileSearchAttributes: AttributeScope {
        let isHighlighted: FileSearchHighlightAttribute
        let swiftUI: SwiftUIAttributes
    }

    var fileSearch: FileSearchAttributes.Type { FileSearchAttributes.self }
}

extension AttributeDynamicLookup {
    subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.FileSearchAttributes, T>) -> T {
        self[T.self]
    }
}

/// Попап поиска файлов: поле запроса и список. ↑/↓ — выбор, Return или щелчок — открыть,
/// Esc — закрыть.
struct FileSearchView: View {
    @Bindable var model: FileSearchModel
    let onOpen: (FileMatch) -> Void
    let onClose: () -> Void
    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
            results
        }
        .frame(width: 620, height: 420)
        .background(Color.theme(.panelBackground))
        .onAppear { queryFocused = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.theme(.textPrimary))
                Spacer()
                if model.isLoading {
                    ProgressView().controlSize(.small)
                }
                Text(countText).font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.theme(.textSecondary))
                TextField(model.mode == .files ? String(localized: "Type file name or path", table: "UIWorkspace", comment: "Search field placeholder") : String(localized: "Filter recent files", table: "UIWorkspace", comment: "Search field placeholder"), text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.theme(.textPrimary))
                    .noFocusRing()
                    .focused($queryFocused)
                    .onSubmit(openSelection)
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

    private var countText: String {
        if model.showsRecentFiles && model.mode == .files { return String(localized: "Recent files", table: "UIWorkspace", comment: "File search caption") }
        return model.totalCount > model.matches.count
            ? String(localized: "\(model.matches.count) of \(model.totalCount)", table: "UIWorkspace", comment: "Match counter: shown of total") : "\(model.totalCount)"
    }

    @ViewBuilder
    private var results: some View {
        if let error = model.loadError, model.matches.isEmpty {
            message(error, token: .statusError)
        } else if model.matches.isEmpty {
            message(emptyText, token: .textDisabled)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.matches.enumerated()), id: \.element.path) { offset, match in
                            HoverRow(isSelected: offset == model.selection) { _ in row(match) }
                                .id(match.path)
                                .onTapGesture { onOpen(match) }
                        }
                    }
                }
                .onChange(of: model.selection) { _, selection in
                    guard model.matches.indices.contains(selection) else { return }
                    proxy.scrollTo(model.matches[selection].path)
                }
            }
        }
    }

    private var emptyText: String {
        if model.isLoading { return String(localized: "Loading project files…", table: "UIWorkspace", comment: "File search empty state") }
        if model.mode == .recentFiles && model.query.isEmpty { return String(localized: "No recent files", table: "UIWorkspace", comment: "File search empty state") }
        return model.query.isEmpty ? String(localized: "No files", table: "UIWorkspace", comment: "File search empty state") : String(localized: "Nothing found", table: "UIWorkspace", comment: "Empty search results")
    }

    private func message(_ text: String, token: ThemeToken) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color.theme(token))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ match: FileMatch) -> some View {
        let text = FileSearchRowText(match)
        return HStack(spacing: 8) {
            Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(Color.theme(.textSecondary))
            Text(styled(text.name, base: .textPrimary)).font(.system(size: 13)).lineLimit(1)
            Text(styled(text.directory, base: .textSecondary)).font(.system(size: 12)).lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
    }

    private func styled(_ string: AttributedString, base: ThemeToken) -> AttributedString {
        var result = string
        result.foregroundColor = Color.theme(base)
        for run in result.runs where run.isHighlighted == true {
            result[run.range].foregroundColor = Color.theme(.accent)
            result[run.range].font = .system(size: 13, weight: .bold)
        }
        return result
    }

    private func openSelection() {
        if let match = model.selectedMatch { onOpen(match) }
    }
}
