import AppKit
import SwiftUI

protocol IslandPresenting: AnyObject {
    var onAction: (IslandAction) -> Void { get set }
    /// Call whenever something changes. A new nudge drops down by itself. Nil takes the island away.
    func update(_ content: IslandContent?)
}

/// Keeps your session time beside the notch, and opens when you hover over it. A walk nudge drops
/// down on the display you're using. If you don't answer, it shrinks back and drops down again
/// every few minutes. A mouth nudge drops down once.
final class IslandController: IslandPresenting {
    struct Timing {
        var nudgeStaysOpen: Duration = .seconds(10)
        /// For one that dropped down by itself. If hovering opened it, it closes as soon as you leave.
        var nudgeStaysOpenAfterHover: Duration = .seconds(3)
        var nudgeDropsAgainAfter: Duration = .seconds(5 * 60)
        var mouthNudgeStaysOpen: Duration = .seconds(6)
    }

    private static let animationTime: Duration = .milliseconds(600)
    var onAction: (IslandAction) -> Void = { _ in }
    private let timing: Timing
    private var panel: NotchPanel?
    private var model: IslandModel?
    private var isClosing = false
    private var openedByHover = false
    private var next: Task<Void, Never>?
    private var arming: Task<Void, Never>?
    private var screenObserver: (any NSObjectProtocol)?

    init(timing: Timing = Timing()) { self.timing = timing }

    func update(_ content: IslandContent?) {
        guard let content else { return hide() }
        guard let model, !isClosing else { return open(content) }
        guard model.content != content else { return }
        let old = model.content.nudge
        model.content = content
        switch (old?.kind, content.nudge?.kind) {
        case (nil, .walk), (nil, .mouth), (.walk, .mouth):
            if let screen = Self.currentScreen { move(to: screen) }
            expand()
        // Back to a walk nudge that already dropped down: it can wait its turn beside the notch.
        case (.walk, nil), (.mouth, nil), (.mouth, .walk):
            collapse()
        case (nil, nil):
            // Your calendar may arrive, or go away, while you're looking.
            if model.presentation.isOpen, model.presentation != openPresentation { present(openPresentation, resizing: true) }
        case (.walk, .walk), (.mouth, .mouth):
            break
        }
    }

    // MARK: Steps

    private func open(_ content: IslandContent) {
        close()
        guard let screen = Self.currentScreen else { return }
        let model = IslandModel(content: content, geometry: NotchGeometry(screen: screen)) { [weak self] in
            self?.onAction($0)
        }
        let content = NotchContentView(host: NotchHostingView(rootView: IslandView(model: model)))
        content.onHover = { [weak self] in self?.hoverChanged($0) }
        let panel = NotchPanel(frame: model.geometry.panelFrame(.expanded, in: screen.frame))
        panel.contentView = content
        self.model = model
        self.panel = panel
        panel.orderFrontRegardless()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        // Let the hidden shape draw once, so there's something to grow from.
        after(.milliseconds(50)) { $0.hasNudge ? $0.expand() : $0.collapse() }
    }

    private func hide() {
        guard model != nil, !isClosing else { return }
        isClosing = true
        arming?.cancel()
        model?.isArmed = false
        present(.hidden)
        after(Self.animationTime) { $0.close() }
    }

    private func expand() {
        guard let model else { return }
        openedByHover = false
        let presentation = openPresentation
        place(presentation)
        present(presentation)
        arming?.cancel()
        // It may already be open with other buttons in the same place.
        model.isArmed = false
        // Hovering is deliberate. A nudge can land under a click that was already on its way.
        let armsAfter: Duration = hasNudge ? .milliseconds(700) : .milliseconds(300)
        arming = Task {
            try? await Task.sleep(for: armsAfter)
            if !Task.isCancelled { model.isArmed = true }
        }
        after(presentation == .photo ? timing.mouthNudgeStaysOpen : timing.nudgeStaysOpen) { $0.collapse() }
    }

    private func collapse() {
        arming?.cancel()
        model?.isArmed = false
        present(.compact)
        after(Self.animationTime) { $0.settle() }
    }

    /// Shrinks the window too, so it doesn't sit over whatever is below the pill.
    private func settle() {
        place(.compact)
        switch model?.content.nudge?.kind {
        case .walk: after(timing.nudgeDropsAgainAfter) { $0.expand() }
        case .mouth: onAction(.dismissMouth)
        case nil: break
        }
    }

    private func hoverChanged(_ isInside: Bool) {
        guard let model else { return }
        switch (model.presentation, isInside) {
        case (.expanded, true), (.scheduled, true), (.photo, true): next?.cancel()
        case (.expanded, false), (.scheduled, false), (.photo, false):
            if hasNudge, !openedByHover {
                after(timing.nudgeStaysOpenAfterHover) { $0.collapse() }
            } else {
                collapse()
            }
        case (.compact, true):
            expand()
            openedByHover = true
        case (.compact, false): after(Self.animationTime) { $0.settle() }
        case (.hidden, _): break
        }
    }

    private func close() {
        next?.cancel()
        arming?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.close()
        panel = nil
        model = nil
        isClosing = false
    }

    // MARK: Helpers

    private var hasNudge: Bool { model?.content.nudge != nil }

    /// How it looks when it's open. A nudge has the island to itself.
    private var openPresentation: NotchGeometry.Presentation {
        switch model?.content.nudge?.kind {
        case .mouth: .photo
        case .walk: .expanded
        case nil: model?.content.schedule == nil ? .expanded : .scheduled
        }
    }

    /// The display with the pointer on it, so a nudge appears where you're looking.
    private static var currentScreen: NSScreen? {
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? .main
    }

    private func screensChanged() {
        // Stay on the same display if it's still there.
        if let screen = panel?.screen ?? Self.currentScreen { move(to: screen) }
    }

    private func move(to screen: NSScreen) {
        guard let model, let panel else { return }
        model.geometry = NotchGeometry(screen: screen)
        // While hidden, the window is already sized for what's about to drop down.
        let presentation = model.presentation == .hidden ? .expanded : model.presentation
        panel.setFrame(model.geometry.panelFrame(presentation, in: screen.frame), display: true)
        updateHoverSize()
    }

    private func place(_ presentation: NotchGeometry.Presentation) {
        guard let model, let panel, let screen = panel.screen ?? Self.currentScreen else { return }
        panel.setFrame(model.geometry.panelFrame(presentation, in: screen.frame), display: true)
    }

    /// - Parameter resizing: for a change of size while it's open. The window grows first, so nothing is cut off,
    ///   and shrinks with the next collapse.
    private func present(_ presentation: NotchGeometry.Presentation, resizing: Bool = false) {
        if resizing, let model, presentation.rowHeight > model.presentation.rowHeight { place(presentation) }
        let animation: Animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.15)
            : presentation.isOpen ? .spring(duration: 0.5, bounce: 0.25) : .spring(duration: 0.4, bounce: 0)
        withAnimation(animation) { model?.presentation = presentation }
        updateHoverSize()
    }

    /// Hovering follows the shape and not the window, which stays big until the island has closed.
    private func updateHoverSize() {
        guard let model else { return }
        (panel?.contentView as? NotchContentView)?.hoverSize = model.geometry.size(model.presentation)
    }

    /// Only one step is ever waiting. Scheduling a new one replaces it.
    private func after(_ delay: Duration, _ step: @escaping (IslandController) -> Void) {
        next?.cancel()
        next = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if let self, !Task.isCancelled { step(self) }
        }
    }
}

final class NotchPanel: NSPanel {
    init(frame: NSRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        // Above the menu bar, below open menus.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    // Never takes the keyboard, so typing carries on in the app you're using.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // The default pushes windows below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Handles clicks in a window that never has focus.
private final class NotchHostingView: NSHostingView<IslandView> {
    required init(rootView: IslandView) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Keeps the island at the top center while the window changes size around it. If the island's own view
/// changed size, SwiftUI would jump it sideways instead of growing it from the notch.
private final class NotchContentView: NSView {
    var onHover: (Bool) -> Void = { _ in }
    /// The size of the island, at the top center.
    var hoverSize = CGSize.zero {
        didSet { updateTrackingAreas() }
    }
    private var hoverArea: NSTrackingArea?
    private let host: NSView

    init(host: NSView) {
        self.host = host
        super.init(frame: CGRect(origin: .zero, size: NotchGeometry.canvas))
        addSubview(host)
        placeHost()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHost()
    }

    private func placeHost() {
        let canvas = NotchGeometry.canvas
        host.frame = CGRect(x: (bounds.width - canvas.width) / 2, y: 0, width: canvas.width, height: canvas.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let shape = NSRect(x: (bounds.width - hoverSize.width) / 2, y: 0, width: hoverSize.width, height: hoverSize.height)
        guard hoverArea?.rect != shape else { return }
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: shape, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        hoverChanged(true, event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoverChanged(false, event)
    }

    private func hoverChanged(_ isInside: Bool, _ event: NSEvent) {
        guard let window, let hoverArea else { return }
        if event.trackingArea === hoverArea { return onHover(isInside) }
        // The shape changed size while this event was on its way, so check where the pointer is now.
        onHover(hoverArea.rect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }
}
