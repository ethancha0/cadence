import AppKit
import SwiftUI

protocol WalkBreakPresenting {
    func show(from start: Date, until end: Date, onCancel: @escaping () -> Void)
    /// The walk is over. Says so, and clears once someone is back at the Mac.
    func finish()
    func hide()
}

/// Dims every display during a walk you chose to take, and keeps up as displays come and go.
final class WalkBreakController: WalkBreakPresenting {
    private var panels: [WalkBreakPanel] = []
    private var model: WalkBreakModel?
    private var welcome: Task<Void, Never>?
    private var screenObserver: (any NSObjectProtocol)?

    func show(from start: Date, until end: Date, onCancel: @escaping () -> Void) {
        close(animated: false)
        model = WalkBreakModel(start: start, end: end) { [weak self] in
            // Once the walk is done, the X only closes the screen.
            if self?.model?.isDone == true { self?.hide() } else { onCancel() }
        }
        coverScreens(animated: true)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.coverScreens(animated: false) }
        }
    }

    func finish() {
        guard let model else { return }
        model.isDone = true
        welcome = Task { [weak self] in
            while !Task.isCancelled, PresenceMonitor.secondsSinceInput > 1 {
                try? await Task.sleep(for: .milliseconds(500))
            }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() { close(animated: true) }

    private func coverScreens(animated: Bool) {
        guard let model else { return }
        closePanels(animated: false)
        panels = NSScreen.screens.map { screen in
            let panel = WalkBreakPanel(frame: screen.frame)
            let host = FirstClickHostingView(rootView: WalkBreakView(model: model))
            host.sizingOptions = []
            host.safeAreaRegions = []
            panel.contentView = host
            panel.setFrame(screen.frame, display: true)
            panel.alphaValue = animated ? 0 : 1
            panel.orderFrontRegardless()
            if animated { Self.fade(panel, to: 1) }
            return panel
        }
        panels.first?.makeKey()
    }

    private func close(animated: Bool) {
        welcome?.cancel()
        welcome = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        model = nil
        closePanels(animated: animated)
    }

    private func closePanels(animated: Bool) {
        for panel in panels {
            if animated {
                // Let clicks through straight away, without waiting for the fade.
                panel.ignoresMouseEvents = true
                Self.fade(panel, to: 0) { panel.close() }
            } else {
                panel.close()
            }
        }
        panels = []
    }

    private static func fade(_ panel: NSPanel, to alpha: CGFloat, then done: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.4
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { done?() }
        }
    }
}

private final class FirstClickHostingView: NSHostingView<WalkBreakView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class WalkBreakPanel: NSPanel {
    init(frame: NSRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    // Takes the keyboard so stray typing doesn't land in the dimmed app underneath.
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp { return }
        super.sendEvent(event)
    }

    // The default pushes windows below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
