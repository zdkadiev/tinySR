import AppKit

/// A transparent host lets the menu's glass sample the windows below it.
@MainActor
final class SettingsWindow: NSPanel {
    private weak var anchor: NSStatusBarButton?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .utilityWindow
    }

    func show(below button: NSStatusBarButton) {
        if anchor !== button, let host = button.window {
            anchor = button
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(anchorMoved), name: name, object: host)
            }
        }
        fitMenu()
        makeKeyAndOrderFront(nil)
    }

    @objc private func anchorMoved() {
        if isVisible { fitMenu() }
    }

    func fitMenu() {
        guard let controller = contentViewController, let screen = anchor?.window?.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let size = controller.preferredContentSize
        // At launch the status item can have zero height until the menu bar lays out.
        let button = anchor?.window?.frame ?? .zero
        let center = button.isEmpty ? visible.maxX : button.midX
        let top = button.isEmpty ? visible.maxY : min(button.minY - 6, visible.maxY)
        let x = min(max(center - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = max(visible.minY, top - size.height)
        setFrame(NSRect(x: x.rounded(), y: y, width: size.width, height: size.height), display: isVisible)
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func resignKey() {
        super.resignKey()
        if isVisible { dismiss() }
    }

    func dismiss() {
        orderOut(nil)
        (contentViewController as? SettingsPanel)?.cancelShortcut()
    }
}
