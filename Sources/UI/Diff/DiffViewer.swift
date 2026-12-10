import Core
import SwiftUI

/// SwiftUI-обёртка diff-вьюера для панелей на SwiftUI. Источник меняется — дифф перечитывается.
public struct DiffViewer: NSViewRepresentable {
    private let reader: any DiffReading
    private let source: DiffSource?
    private let onCommitScopeChange: ((DiffSource, DiffCommitScope) -> Void)?

    public init(
        reader: any DiffReading, source: DiffSource?,
        onCommitScopeChange: ((DiffSource, DiffCommitScope) -> Void)? = nil
    ) {
        self.reader = reader
        self.source = source
        self.onCommitScopeChange = onCommitScopeChange
    }

    public func makeCoordinator() -> DiffViewerController {
        DiffViewerController(reader: reader)
    }

    public func makeNSView(context: Context) -> DiffViewerView {
        let controller = context.coordinator
        controller.onCommitScopeChange = onCommitScopeChange
        if let source { controller.show(source) }
        return controller.view
    }

    public func updateNSView(_ view: DiffViewerView, context: Context) {
        let controller = context.coordinator
        controller.onCommitScopeChange = onCommitScopeChange
        if let source, controller.source != source {
            controller.show(source)
        }
    }
}
