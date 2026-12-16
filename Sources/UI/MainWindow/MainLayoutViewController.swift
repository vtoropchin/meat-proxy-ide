import AppKit
import Core
import Observation
import SwiftUI

/// Раскладка окна проекта: полосы инструментов по краям, зоны панелей вокруг редактора,
/// статус-бар снизу.
///
/// ```
/// ┌──┬────────┬───────────────┬────────┬──┐
/// │ s│  left  │    editor     │  right │ s│
/// │ t│        ├───────────────┤        │ t│
/// │ r│        │    bottom     │        │ r│
/// ├──┴────────┴───────────────┴────────┴──┤
/// │ status bar                            │
/// └───────────────────────────────────────┘
/// ```
/// Состояние (видимость, размеры, открытые панели) хранит `ProjectLayout`; этот контроллер
/// только отражает его в split view и сообщает о перетаскивании разделителей.
@MainActor
final class MainLayoutViewController: NSViewController, NSSplitViewDelegate {
    static let stripeWidth: CGFloat = 40
    static let statusBarHeight: CGFloat = 24
    static let headerHeight: CGFloat = 30
    static let editorMinimumWidth: CGFloat = 240
    static let editorMinimumHeight: CGFloat = 120

    let context: ProjectContext
    private let registry: PanelRegistry
    private var layout: ProjectLayout { context.layout }

    private let horizontalSplit = ThemedSplitView()
    private let centerSplit = ThemedSplitView()
    private var zoneViews: [PanelZone: ZoneContainerView] = [:]
    private var panelViews: [PanelID: NSView] = [:]
    private lazy var editorView: NSView = registry.makeEditorArea(context)

    private var rightStripeWidth: CGFloat = 0
    /// Позиции разделителей выставлены из модели хотя бы раз (есть ненулевые размеры).
    private var hasAppliedSizes = false

    init(context: ProjectContext, registry: PanelRegistry) {
        self.context = context
        self.registry = registry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Построение

    override func loadView() {
        let root = NSView()
        for zone in PanelZone.allCases {
            zoneViews[zone] = ZoneContainerView(
                header: NSHostingView(rootView: ZoneHeaderView(zone: zone, registry: registry, layout: layout, context: context)),
                headerHeight: Self.headerHeight
            )
        }

        // Размеры зон записываются только по окончании перетаскивания разделителя пользователем:
        // изменения размера окна и программные расстановки в раскладку не попадают.
        horizontalSplit.onDividerDragEnded = { [weak self] in self?.dividerDragEnded() }
        centerSplit.onDividerDragEnded = { [weak self] in self?.dividerDragEnded() }

        centerSplit.isVertical = false
        centerSplit.dividerStyle = .thin
        centerSplit.delegate = self
        centerSplit.addArrangedSubview(editorView)
        centerSplit.addArrangedSubview(zoneViews[.bottom]!)

        horizontalSplit.isVertical = true
        horizontalSplit.dividerStyle = .thin
        horizontalSplit.delegate = self
        horizontalSplit.addArrangedSubview(zoneViews[.left]!)
        horizontalSplit.addArrangedSubview(centerSplit)
        horizontalSplit.addArrangedSubview(zoneViews[.right]!)
        // При изменении размера окна зоны держат размер, растягивается редактор.
        horizontalSplit.setHoldingPriority(.init(260), forSubviewAt: 0)
        horizontalSplit.setHoldingPriority(.init(240), forSubviewAt: 1)
        horizontalSplit.setHoldingPriority(.init(260), forSubviewAt: 2)
        centerSplit.setHoldingPriority(.init(240), forSubviewAt: 0)
        centerSplit.setHoldingPriority(.init(260), forSubviewAt: 1)

        let leftStripe = NSHostingView(rootView: ToolStripeView(
            top: registry.panels(in: .left), bottom: registry.panels(in: .bottom), layout: layout, edge: .leading))
        let rightPanels = registry.panels(in: .right)
        let rightStripe = NSHostingView(rootView: ToolStripeView(
            top: rightPanels, bottom: [], layout: layout, edge: .trailing))
        rightStripe.isHidden = rightPanels.isEmpty
        let statusBar = NSHostingView(rootView: StatusBarView(
            repository: context.repository, branches: context.branches, symbols: context.symbols,
            navigation: context.symbolNavigation))

        for view in [leftStripe, rightStripe, horizontalSplit, statusBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        rightStripeWidth = rightPanels.isEmpty ? 0 : Self.stripeWidth
        NSLayoutConstraint.activate([
            leftStripe.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            leftStripe.topAnchor.constraint(equalTo: root.topAnchor),
            leftStripe.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            leftStripe.widthAnchor.constraint(equalToConstant: Self.stripeWidth),

            rightStripe.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rightStripe.topAnchor.constraint(equalTo: root.topAnchor),
            rightStripe.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            rightStripe.widthAnchor.constraint(equalToConstant: rightStripeWidth),

            horizontalSplit.leadingAnchor.constraint(equalTo: leftStripe.trailingAnchor),
            horizontalSplit.trailingAnchor.constraint(equalTo: rightStripe.leadingAnchor),
            horizontalSplit.topAnchor.constraint(equalTo: root.topAnchor),
            horizontalSplit.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: Self.statusBarHeight),

            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 640),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 400),
        ])
        view = root
        trackLayout()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Позиции разделителей осмысленны только при настоящих размерах окна.
        if !hasAppliedSizes, horizontalSplit.bounds.width > 0, centerSplit.bounds.height > 0 {
            hasAppliedSizes = true
            apply(layout.layout)
        }
    }

    // MARK: Модель → вью

    /// Следит за `ProjectLayout`: каждое изменение раскладки применяется к split view.
    private func trackLayout() {
        let current = withObservationTracking {
            layout.layout
        } onChange: { [weak self] in
            // onChange приходит до записи нового значения: применяем на следующем ходу.
            Task { @MainActor [weak self] in self?.trackLayout() }
        }
        apply(current)
    }

    private func apply(_ state: WindowLayout) {
        guard isViewLoaded else { return }
        for zone in PanelZone.allCases {
            guard let container = zoneViews[zone] else { continue }
            let zoneState = state[zone]
            container.isHidden = !zoneState.isVisible
            if zoneState.isVisible, let id = zoneState.activePanel {
                container.setContent(panelView(for: id))
            }
        }
        horizontalSplit.adjustSubviews()
        centerSplit.adjustSubviews()
        guard hasAppliedSizes else { return }

        updateMinimumWindowSize(state)
        // Сохранённые размеры подгоняются под место в окне; в модели они не меняются.
        let fitted = Self.fittedSideSizes(
            width: horizontalSplit.bounds.width, divider: horizontalSplit.dividerThickness,
            left: state.left.isVisible ? CGFloat(state.left.size) : nil,
            right: state.right.isVisible ? CGFloat(state.right.size) : nil)
        if let left = fitted.left, abs(zoneViews[.left]!.frame.width - left) > 0.5 {
            horizontalSplit.setPosition(left, ofDividerAt: 0)
        }
        if let right = fitted.right, abs(zoneViews[.right]!.frame.width - right) > 0.5 {
            horizontalSplit.setPosition(
                horizontalSplit.bounds.width - right - horizontalSplit.dividerThickness, ofDividerAt: 1)
        }
        if state.bottom.isVisible {
            let height = centerSplit.bounds.height
            let divider = centerSplit.dividerThickness
            let limits = ZoneSizeLimits.for(.bottom)
            let bottom = max(
                CGFloat(limits.minimum),
                min(CGFloat(state.bottom.size), height - Self.editorMinimumHeight - divider))
            if abs(zoneViews[.bottom]!.frame.height - bottom) > 0.5 {
                centerSplit.setPosition(height - bottom - divider, ofDividerAt: 0)
            }
        }
    }

    /// Применить раскладку заново: после изменения размера окна зоны возвращаются
    /// к сохранённым размерам, насколько позволяет место.
    func reapplyLayout() {
        guard hasAppliedSizes else { return }
        apply(layout.layout)
    }

    /// Ширины боковых зон, которые помещаются в `width` вместе с минимальным редактором.
    /// Нехватка места забирается сначала у правой зоны, затем у левой, не ниже их минимума.
    static func fittedSideSizes(
        width: CGFloat, divider: CGFloat, left: CGFloat?, right: CGFloat?
    ) -> (left: CGFloat?, right: CGFloat?) {
        let leftMin = CGFloat(ZoneSizeLimits.for(.left).minimum)
        let rightMin = CGFloat(ZoneSizeLimits.for(.right).minimum)
        var fittedLeft = left
        var fittedRight = right
        let dividers = CGFloat((left == nil ? 0 : 1) + (right == nil ? 0 : 1)) * divider
        var excess = (left ?? 0) + (right ?? 0) + editorMinimumWidth + dividers - width
        if excess > 0, let r = fittedRight {
            let cut = min(excess, max(0, r - rightMin))
            fittedRight = r - cut
            excess -= cut
        }
        if excess > 0, let l = fittedLeft {
            fittedLeft = l - min(excess, max(0, l - leftMin))
        }
        return (fittedLeft, fittedRight)
    }

    /// Окно не сжимается сильнее, чем нужно видимым зонам в их минимуме и редактору.
    private func updateMinimumWindowSize(_ state: WindowLayout) {
        guard let window = view.window else { return }
        let divider = horizontalSplit.dividerThickness
        var width = Self.stripeWidth + rightStripeWidth + Self.editorMinimumWidth
        for zone in [PanelZone.left, .right] where state[zone].isVisible {
            width += CGFloat(ZoneSizeLimits.for(zone).minimum) + divider
        }
        var height = Self.statusBarHeight + Self.editorMinimumHeight
        if state.bottom.isVisible {
            height += CGFloat(ZoneSizeLimits.for(.bottom).minimum) + centerSplit.dividerThickness
        }
        window.contentMinSize = NSSize(width: max(width, 640), height: max(height, 400))
    }

    /// Пользователь отпустил разделитель: размеры видимых зон записываются в раскладку.
    func dividerDragEnded() {
        guard hasAppliedSizes else { return }
        if let left = zoneViews[.left], !left.isHidden {
            layout.resize(.left, to: Double(left.frame.width))
        }
        if let right = zoneViews[.right], !right.isHidden {
            layout.resize(.right, to: Double(right.frame.width))
        }
        if let bottom = zoneViews[.bottom], !bottom.isHidden {
            layout.resize(.bottom, to: Double(bottom.frame.height))
        }
    }

    /// Контейнер зоны (для тестов и проверки раскладки).
    func zoneView(_ zone: PanelZone) -> NSView? {
        zoneViews[zone]
    }

    /// Горизонтальный split: левая зона | центр | правая зона.
    var sideSplitView: NSSplitView { horizontalSplit }

    /// Уже созданное вью панели (и скрытой тоже); `nil` — панель ещё не показывали.
    func loadedPanelView(for id: PanelID) -> NSView? { panelViews[id] }

    private func panelView(for id: PanelID) -> NSView {
        if let view = panelViews[id] { return view }
        let view = registry.descriptor(for: id)?.makeView(context)
            ?? NSHostingView(rootView: PlaceholderPanelView(title: id.rawValue, symbol: "questionmark.square.dashed"))
        panelViews[id] = view
        return view
    }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    /// Разделитель у скрытой зоны не рисуется и не перетаскивается.
    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        let subviews = splitView.arrangedSubviews
        guard dividerIndex + 1 < subviews.count else { return false }
        return subviews[dividerIndex].isHidden || subviews[dividerIndex + 1].isHidden
    }

    /// При изменении размера окна растягивается только редактор, зоны сохраняют размер.
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === centerSplit || view === editorView
    }

    func splitView(
        _ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let (zone, isLeading) = zoneAtDivider(splitView, dividerIndex)
        let limits = ZoneSizeLimits.for(zone)
        let extent = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        if isLeading {
            return CGFloat(limits.minimum)
        }
        // Зона после разделителя: минимум позиции ограничен её максимальным размером и редактором.
        let fromZone = extent - CGFloat(limits.maximum) - splitView.dividerThickness
        let editorMinimum = splitView.isVertical ? leftExtentForEditor() : Self.editorMinimumHeight
        return max(fromZone, editorMinimum)
    }

    func splitView(
        _ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let (zone, isLeading) = zoneAtDivider(splitView, dividerIndex)
        let limits = ZoneSizeLimits.for(zone)
        let extent = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        if isLeading {
            // Левая зона: не больше своего максимума и оставляет место редактору и правой зоне.
            return min(CGFloat(limits.maximum), extent - rightExtentForEditor())
        }
        return extent - CGFloat(limits.minimum) - splitView.dividerThickness
    }

    // MARK: Вспомогательное

    /// Зона, примыкающая к разделителю, и лежит ли она до него (слева/сверху).
    private func zoneAtDivider(_ splitView: NSSplitView, _ index: Int) -> (PanelZone, Bool) {
        if splitView === centerSplit { return (.bottom, false) }
        return index == 0 ? (.left, true) : (.right, false)
    }

    /// Минимальная позиция правого разделителя: левая зона плюс минимальный редактор.
    private func leftExtentForEditor() -> CGFloat {
        let left = zoneViews[.left].map { $0.isHidden ? 0 : $0.frame.width + horizontalSplit.dividerThickness } ?? 0
        return left + Self.editorMinimumWidth
    }

    /// Сколько места справа от левого разделителя нужно редактору и правой зоне.
    private func rightExtentForEditor() -> CGFloat {
        let right = zoneViews[.right].map { $0.isHidden ? 0 : $0.frame.width + horizontalSplit.dividerThickness } ?? 0
        return right + Self.editorMinimumWidth + horizontalSplit.dividerThickness
    }
}

/// Split view с разделителем цвета темы.
final class ThemedSplitView: NSSplitView {
    /// Пользователь закончил перетаскивать разделитель.
    var onDividerDragEnded: () -> Void = {}

    override var dividerColor: NSColor { .theme(.separator) }

    override func mouseDown(with event: NSEvent) {
        // Перетаскивание разделителя NSSplitView ведёт синхронно внутри super: возврат из него —
        // конец перетаскивания. Сюда же по цепочке ответчиков доходят щелчки из панелей —
        // их отличает то, что точка лежит внутри одной из видимых панелей, а не на разделителе.
        let point = convert(event.locationInWindow, from: nil)
        let onDivider = !arrangedSubviews.contains { !$0.isHidden && $0.frame.contains(point) }
        super.mouseDown(with: event)
        if onDivider {
            onDividerDragEnded()
        }
    }
}

/// Контейнер зоны: шапка сверху, под ней вью открытой панели.
final class ZoneContainerView: NSView {
    private let contentArea = NSView()
    private weak var current: NSView?

    init(header: NSView, headerHeight: CGFloat) {
        super.init(frame: .zero)
        header.translatesAutoresizingMaskIntoConstraints = false
        contentArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(contentArea)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: headerHeight),
            contentArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentArea.topAnchor.constraint(equalTo: header.bottomAnchor),
            contentArea.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Показать вью панели; прежняя снимается, но не уничтожается (её держит кэш окна).
    func setContent(_ view: NSView) {
        guard view !== current else { return }
        current?.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            view.topAnchor.constraint(equalTo: contentArea.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor),
        ])
        current = view
    }
}
