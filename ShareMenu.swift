// The Capture-button menu. On a Switch controller, pressing Capture (the
// Share button) opens a small menu below the menu bar icon:
//   - while Ocarina of Time is running: Quit Game / Cancel
//   - otherwise, while the OOT-Test drive is mounted: Eject OOT-Test / Cancel
// It opens with Cancel selected and takes the focus. The d-pad or left stick
// moves the selection, A chooses, B (or Capture again) cancels. The arrow
// keys, Return and Escape, and the mouse, work too.
import AppKit
import GameController

final class ShareMenu: NSObject, NSWindowDelegate {
    static let gameBundleID = "org.nxnative.0400486024dec000"
    static let gameBundleName = "Ocarina of Time.app"
    static let driveName = "OOT-Test"

    enum Action { case quitGame(NSRunningApplication), eject(URL), cancel }
    struct Item { let title: String; let action: Action }

    private let statusItem: NSStatusItem
    private var panel: MenuPanel?
    private var view: MenuView?
    private var items: [Item] = []
    private var selected = 0
    /// The app given the focus back on Cancel: the game, or whatever was in front.
    private var returnTo: NSRunningApplication?
    /// Where the left stick is: 1 up, -1 down, 0 centred. A move is one step.
    private var stickZone = 0

    init(statusItem: NSStatusItem) {
        self.statusItem = statusItem
    }

    var isOpen: Bool { panel != nil }

    /// A Nintendo controller: GameController reports its face buttons by their
    /// labels, so buttonA is the button marked A.
    static func isSwitch(_ c: GCController) -> Bool {
        let k = c.productCategory
        return k.contains("Switch") || k.contains("Joy-Con")
    }

    /// Installs the button handlers on a controller. Safe to call again.
    func attach(_ c: GCController) {
        guard Self.isSwitch(c) else { return }
        if let share = c.physicalInputProfile.buttons[GCInputButtonShare] {
            // Without this macOS may take Capture as a screenshot gesture.
            share.preferredSystemGestureState = .disabled
            share.pressedChangedHandler = { [weak self] _, _, down in if down { self?.capturePressed() } }
        }
        guard let g = c.extendedGamepad else { return }
        g.dpad.up.pressedChangedHandler = { [weak self] _, _, down in if down { self?.move(-1) } }
        g.dpad.down.pressedChangedHandler = { [weak self] _, _, down in if down { self?.move(1) } }
        g.buttonA.pressedChangedHandler = { [weak self] _, _, down in if down { self?.choose() } }
        g.buttonB.pressedChangedHandler = { [weak self] _, _, down in if down { self?.cancel() } }
        g.leftThumbstick.yAxis.valueChangedHandler = { [weak self] _, y in self?.stick(y) }
    }

    // MARK: opening

    func capturePressed() {
        if isOpen { cancel(); return }
        if let game = Self.runningGame() {
            open([Item(title: "Quit Game", action: .quitGame(game)),
                  Item(title: "Cancel", action: .cancel)], returnTo: game)
        } else if let drive = Self.driveURL() {
            open([Item(title: "Eject \(Self.driveName)", action: .eject(drive)),
                  Item(title: "Cancel", action: .cancel)], returnTo: frontApp())
        }
    }

    /// The game's window process. The bundle runs two processes under its id: a
    /// background launcher (nxnative) and its child, the app with the window
    /// (dmhost). Only the second answers ⌘Q's quit and can take the focus.
    private static func runningGame() -> NSRunningApplication? {
        let matches = NSWorkspace.shared.runningApplications.filter(isGame)
        return matches.first { $0.activationPolicy == .regular } ?? matches.first
    }

    private static func isGame(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && (app.bundleIdentifier == gameBundleID || app.bundleURL?.lastPathComponent == gameBundleName)
    }

    private static func driveURL() -> URL? {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey],
                                                            options: [.skipHiddenVolumes]) ?? []
        return volumes.first { (try? $0.resourceValues(forKeys: [.volumeNameKey]).volumeName) == driveName }
    }

    private func frontApp() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        return front == NSRunningApplication.current ? nil : front
    }

    /// Shows the menu with Cancel (the last item) selected and gives it the focus.
    /// message: a dimmed line above the items.
    private func open(_ items: [Item], message: String? = nil, returnTo: NSRunningApplication?) {
        dismissPanel()
        self.items = items
        self.returnTo = returnTo
        selected = items.count - 1
        stickZone = 0

        let view = MenuView(titles: items.map(\.title), message: message)
        view.selected = selected
        view.onHover = { [weak self] i in self?.select(i) }
        view.onClick = { [weak self] i in self?.select(i); self?.choose() }
        let size = view.fittingSize

        let panel = MenuPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        // Over a fullscreen game too.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onKey = { [weak self] key in self?.key(key) }

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = .menu
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = Self.roundedMask(radius: MenuView.cornerRadius)
        effect.addSubview(view)
        view.frame = effect.bounds
        panel.contentView = effect

        panel.setFrameTopLeftPoint(anchorPoint(width: size.width))
        self.panel = panel
        self.view = view

        statusItem.button?.highlight(true)
        // NSApp.activate is refused from the background (cooperative activation,
        // macOS 14 and later); asking Launch Services to open the app itself
        // brings it forward, as clicking it in the Dock would.
        NSApp.activate()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Just below the icon, left edges aligned, as a status item's menu opens.
    private func anchorPoint(width: CGFloat) -> NSPoint {
        if let button = statusItem.button, let window = button.window, let screen = window.screen ?? NSScreen.main {
            let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
            let x = min(icon.minX, screen.frame.maxX - 8 - width)
            return NSPoint(x: x, y: window.frame.minY - 4)
        }
        let screen = NSScreen.main?.frame ?? .zero
        return NSPoint(x: screen.maxX - 240, y: screen.maxY - 30)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    // MARK: input

    private func stick(_ y: Float) {
        // Past half way is a push; back inside 0.3 recentres (no jitter at the edge).
        let zone = y > 0.5 ? 1 : y < -0.5 ? -1 : abs(y) < 0.3 ? 0 : stickZone
        guard zone != stickZone else { return }
        stickZone = zone
        if zone != 0 { move(-zone) }
    }

    private func move(_ by: Int) {
        guard isOpen else { return }
        select(min(max(selected + by, 0), items.count - 1))
    }

    private func select(_ i: Int) {
        guard isOpen, items.indices.contains(i) else { return }
        selected = i
        view?.selected = i
    }

    private func key(_ key: MenuPanel.Key) {
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .choose: choose()
        case .cancel: cancel()
        }
    }

    // MARK: choosing

    func cancel() {
        guard isOpen else { return }
        close(returnFocus: true)
    }

    private func choose() {
        guard isOpen, items.indices.contains(selected) else { return }
        switch items[selected].action {
        case .cancel:
            close(returnFocus: true)
        case .quitGame(let game):
            close(returnFocus: false)
            game.terminate()   // the quit Apple event, as ⌘Q sends
        case .eject(let url):
            let back = returnTo
            close(returnFocus: true)
            eject(url, returnTo: back)
        }
    }

    private func eject(_ url: URL, returnTo: NSRunningApplication?) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            } catch {
                DispatchQueue.main.async {
                    self.open([Item(title: "OK", action: .cancel)],
                              message: "Couldn't eject \(Self.driveName): \(error.localizedDescription)",
                              returnTo: returnTo)
                }
            }
        }
    }

    /// Closes the menu. returnFocus: give the focus back (the game on Cancel);
    /// otherwise step aside and let macOS pick the next app.
    func close(returnFocus: Bool) {
        guard isOpen else { return }
        let back = returnTo
        dismissPanel()
        if returnFocus, let app = back, !app.isTerminated {
            app.activate()
        } else {
            NSApp.hide(nil)
        }
    }

    private func dismissPanel() {
        guard let panel else { return }
        self.panel = nil
        view = nil
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
    }

    /// A click in another app or window closes the menu, as a menu does.
    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        dismissPanel()
    }
}

/// A borderless panel that can take the focus and passes the menu keys on.
final class MenuPanel: NSPanel {
    enum Key { case up, down, choose, cancel }
    var onKey: ((Key) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 126: onKey?(.up)
        case 125: onKey?(.down)
        case 36, 76, 49: onKey?(.choose)   // Return, Enter, Space
        case 53: onKey?(.cancel)            // Escape
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onKey?(.cancel) }
}

/// Draws the rows, menu style: the selected one in the accent colour.
final class MenuView: NSView {
    static let cornerRadius: CGFloat = 10
    private let rowHeight: CGFloat = 22
    private let pad: CGFloat = 5          // above the first row and below the last
    private let inset: CGFloat = 5        // the highlight's inset from the sides
    private let textInset: CGFloat = 14
    private let font = NSFont.menuFont(ofSize: 0)

    private let titles: [String]
    private let message: String?
    var selected = 0 { didSet { needsDisplay = true } }
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?

    init(titles: [String], message: String?) {
        self.titles = titles
        self.message = message
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var messageHeight: CGFloat { message == nil ? 0 : rowHeight + 1 }

    override var fittingSize: NSSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let widest = (titles + [message].compactMap { $0 })
            .map { ($0 as NSString).size(withAttributes: attrs).width }.max() ?? 0
        return NSSize(width: max(170, ceil(widest) + textInset * 2 + 10),
                      height: pad * 2 + messageHeight + rowHeight * CGFloat(titles.count))
    }

    private func rowRect(_ i: Int) -> NSRect {
        NSRect(x: inset, y: pad + messageHeight + rowHeight * CGFloat(i), width: bounds.width - inset * 2, height: rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let message {
            draw(message, in: NSRect(x: inset, y: pad, width: bounds.width - inset * 2, height: rowHeight),
                 color: .secondaryLabelColor)
        }
        for (i, title) in titles.enumerated() {
            let r = rowRect(i)
            let on = i == selected
            if on {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            }
            draw(title, in: r, color: on ? .selectedMenuItemTextColor : .labelColor)
        }
    }

    private func draw(_ text: String, in r: NSRect, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let h = (text as NSString).size(withAttributes: attrs).height
        (text as NSString).draw(at: NSPoint(x: r.minX + textInset - inset, y: r.minY + (r.height - h) / 2), withAttributes: attrs)
    }

    private func row(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return titles.indices.first { rowRect($0).contains(p) }
    }

    override func mouseMoved(with event: NSEvent) { if let i = row(at: event) { onHover?(i) } }
    override func mouseUp(with event: NSEvent) { if let i = row(at: event) { onClick?(i) } }
}
