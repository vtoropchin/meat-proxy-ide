import AppKit
import Core

/// Цвета линий графа: токены темы по кругу (отдельных токенов графа в палитре нет —
/// берутся различимые акцентные цвета статусов и подсветки).
enum GraphPalette {
    static let tokens: [ThemeToken] = [
        .accent, .fileStatusAdded, .syntaxKeyword, .fileStatusModified, .syntaxString,
        .statusWarning, .syntaxFunction, .fileStatusRenamed, .syntaxNumber, .fileStatusDeleted,
    ]

    @MainActor static let colors: [NSColor] = tokens.map { NSColor.theme($0) }

    @MainActor static func color(_ index: UInt16) -> NSColor {
        colors[Int(index) % colors.count]
    }
}

/// Размеры графа в строке таблицы.
enum GraphMetrics {
    static let laneWidth: CGFloat = 14
    static let nodeRadius: CGFloat = 3.5
    static let lineWidth: CGFloat = 1.5
    /// Больше дорожек не рисуется: правее обрезается (широкие истории `--all`).
    static let maxLanes = 24

    static func width(lanes: Int) -> CGFloat {
        CGFloat(min(max(lanes, 1), maxLanes)) * laneWidth
    }

    static func x(_ lane: UInt16) -> CGFloat {
        (CGFloat(lane) + 0.5) * laneWidth
    }
}

/// Граф одной строки: отрезки линий и узел коммита.
@MainActor
final class GraphCellView: NSView {
    var row: GraphRow? {
        didSet { if oldValue != row { needsDisplay = true } }
    }
    var isMerge = false {
        didSet { if oldValue != isMerge { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let height = bounds.height
        let middle = height / 2
        let limit = UInt16(GraphMetrics.maxLanes)
        for edge in row.edges where edge.from < limit && edge.to < limit {
            let path = NSBezierPath()
            path.lineWidth = GraphMetrics.lineWidth
            path.lineCapStyle = .round
            let fromX = GraphMetrics.x(edge.from)
            let toX = GraphMetrics.x(edge.to)
            switch edge.half {
            case .upper:
                path.move(to: NSPoint(x: fromX, y: 0))
                if fromX == toX {
                    path.line(to: NSPoint(x: toX, y: middle))
                } else {
                    // Сходящаяся линия: изгиб к узлу.
                    path.curve(
                        to: NSPoint(x: toX, y: middle), controlPoint1: NSPoint(x: fromX, y: middle * 0.6),
                        controlPoint2: NSPoint(x: toX, y: middle * 0.4))
                }
            case .lower:
                path.move(to: NSPoint(x: fromX, y: middle))
                if fromX == toX {
                    path.line(to: NSPoint(x: toX, y: height))
                } else {
                    path.curve(
                        to: NSPoint(x: toX, y: height), controlPoint1: NSPoint(x: fromX, y: middle + middle * 0.6),
                        controlPoint2: NSPoint(x: toX, y: middle + middle * 0.4))
                }
            }
            GraphPalette.color(edge.color).setStroke()
            path.stroke()
        }
        guard row.lane < limit else { return }
        let center = NSPoint(x: GraphMetrics.x(row.lane), y: middle)
        let radius = GraphMetrics.nodeRadius
        let node = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        let color = GraphPalette.color(row.color)
        if isMerge {
            // Merge-коммит — кольцо.
            NSColor.theme(.panelBackground).setFill()
            node.fill()
            node.lineWidth = GraphMetrics.lineWidth
            color.setStroke()
            node.stroke()
        } else {
            color.setFill()
            node.fill()
        }
    }
}
