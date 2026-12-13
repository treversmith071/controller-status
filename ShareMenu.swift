// The Capture-button menu. On a Switch controller, pressing Capture (the
// Share button) opens a small menu below the menu bar icon, which widens to
// show the battery while the menu is open. Disconnect Controller is always
// first (it disconnects the controller that pressed Capture, as System
// Settings' Disconnect Controller does), then:
//   - while Ocarina of Time is running: Quit Game / <L Volume R> / Full
//     Screen (or Exit Full Screen) / Cancel. With <L Volume R> selected, L
//     and R (or the left and right arrow keys) turn the Mac's volume down
//     and up, and the menu stays open.
//   - otherwise, while the OOT-Test drive is mounted: Eject OOT-Test / Cancel
//   - otherwise just Cancel
// It opens with Cancel selected and takes the focus. The d-pad or left stick
// moves the selection, A chooses, B (or Capture again) cancels. The arrow
// keys, Return and Escape, and the mouse, work too.
import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import GameController
import IOBluetooth

final class ShareMenu: NSObject, NSWindowDelegate {
    static let gameBundleID = "org.nxnative.0400486024dec000"
    static let gameBundleName = "Ocarina of Time.app"
    static let driveName = "OOT-Test"

    enum Action { case disconnect(GCController?), quitGame(NSRunningApplication), volume, fullScreen(NSRunningApplication, enter: Bool), eject(URL), cancel }
    struct Item { let title: String; let action: Action }

    private let statusItem: NSStatusItem
    private var panel: MenuPanel?
    private var view: MenuView?
    /// The stand-in icon shown while the menu bar is hidden (a full screen app).
    private var stand: NSPanel?
    private var items: [Item] = []
    private var selected = 0
    /// The app given the focus back on Cancel: the game, or whatever was in front.
    private var returnTo: NSRunningApplication?
    /// Where the left stick is: 1 up, -1 down, 0 centred. A move is one step.
    private var stickZone = 0

    /// Widens the menu bar item to show the battery while the menu is open
    /// (true) and lets it go back when it closes (false). Returns the width the
    /// item is heading to, so the menu can line up with its left edge.
    var expandItem: ((Bool) -> CGFloat)?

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
            share.pressedChangedHandler = { [weak self, weak c] _, _, down in if down { self?.capturePressed(from: c) } }
        }
        guard let g = c.extendedGamepad else { return }
        g.dpad.up.pressedChangedHandler = { [weak self] _, _, down in if down { self?.move(-1) } }
        g.dpad.down.pressedChangedHandler = { [weak self] _, _, down in if down { self?.move(1) } }
        g.buttonA.pressedChangedHandler = { [weak self] _, _, down in if down { self?.choose() } }
        g.buttonB.pressedChangedHandler = { [weak self] _, _, down in if down { self?.cancel() } }
        g.leftThumbstick.yAxis.valueChangedHandler = { [weak self] _, y in self?.stick(y) }
        g.leftShoulder.pressedChangedHandler = { [weak self] _, _, down in if down { self?.volume(-1) } }
        g.rightShoulder.pressedChangedHandler = { [weak self] _, _, down in if down { self?.volume(1) } }
    }

    // MARK: opening

    /// controller: the one whose Capture was pressed (nil from the test signal:
    /// then the first connected one).
    func capturePressed(from controller: GCController? = nil) {
        if isOpen { cancel(); return }
        let disconnect = Item(title: "Disconnect Controller",
                              action: .disconnect(controller ?? GCController.controllers().first))
        if let game = Self.runningGame() {
            let full = Self.isFullScreen(game)
            open([disconnect,
                  Item(title: "Quit Game", action: .quitGame(game)),
                  Item(title: "<L Volume R>", action: .volume),
                  Item(title: full ? "Exit Full Screen" : "Full Screen", action: .fullScreen(game, enter: !full)),
                  Item(title: "Cancel", action: .cancel)], returnTo: game)
        } else if let drive = Self.driveURL() {
            open([disconnect,
                  Item(title: "Eject \(Self.driveName)", action: .eject(drive)),
                  Item(title: "Cancel", action: .cancel)], returnTo: frontApp())
        } else {
            open([disconnect, Item(title: "Cancel", action: .cancel)], returnTo: frontApp())
        }
    }

    /// The game's window process. The bundle runs two processes under its id: a
    /// launcher (nxnative) and its child, the app with the window (dmhost).
    /// Only the second answers ⌘Q's quit and has the window to change. The
    /// launcher is a background process, except when it has shown its settings
    /// window at launch: then it is a regular app too, so the process with a
    /// game window decides, and the activation policy only breaks a tie.
    private static func runningGame() -> NSRunningApplication? {
        let matches = NSWorkspace.shared.runningApplications.filter(isGame)
        let windowed = Set((CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
            .compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        return matches.first { windowed.contains($0.processIdentifier) && $0.activationPolicy == .regular }
            ?? matches.first { windowed.contains($0.processIdentifier) }
            ?? matches.first { $0.activationPolicy == .regular }
            ?? matches.first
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

        let itemWidth = expandItem?(true)
        panel.setFrameTopLeftPoint(placeStandIn(menuWidth: size.width, itemWidth: itemWidth))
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

    /// Where the menu's top left goes: just below the icon, left edges aligned,
    /// as a status item's menu opens. While the menu bar is hidden (a full
    /// screen app), shows a stand-in icon where the real one sits, so the menu
    /// still visibly comes from it. itemWidth: the width the item is widening
    /// to; it grows to the left, so its left edge ends up that far from its right.
    private func placeStandIn(menuWidth: CGFloat, itemWidth: CGFloat?) -> NSPoint {
        guard let button = statusItem.button, let window = button.window, let screen = NSScreen.main else {
            let screen = NSScreen.main?.frame ?? .zero
            return NSPoint(x: screen.maxX - 240, y: screen.maxY - 30)
        }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let left = itemWidth.map { icon.maxX - $0 } ?? icon.minX
        let x = min(left, screen.frame.maxX - 8 - menuWidth)
        guard Self.menuBarHidden(itemWindow: window, screen: screen) else {
            return NSPoint(x: x, y: window.frame.minY - 4)
        }
        // The bar's band at the top of the screen, as tall as the menu bar.
        let barHeight = window.frame.height
        let pillHeight = min(barHeight - 6, 30), pillWidth = max(icon.width + 10, 40)
        let frame = NSRect(x: icon.midX - pillWidth / 2, y: screen.frame.maxY - barHeight + (barHeight - pillHeight) / 2,
                           width: pillWidth, height: pillHeight)
        let stand = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        stand.isOpaque = false
        stand.backgroundColor = .clear
        stand.hasShadow = true
        stand.level = .popUpMenu
        stand.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        stand.isReleasedWhenClosed = false
        stand.ignoresMouseEvents = true
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        effect.material = .menu
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = Self.roundedMask(radius: pillHeight / 2)
        let glyph = NSImageView(frame: effect.bounds)
        glyph.image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: "Game controller")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        glyph.contentTintColor = .labelColor
        glyph.imageScaling = .scaleNone
        effect.addSubview(glyph)
        stand.contentView = effect
        stand.orderFrontRegardless()
        self.stand = stand
        return NSPoint(x: min(frame.minX, screen.frame.maxX - 8 - menuWidth), y: frame.minY - 4)
    }

    /// The menu bar is hidden: the icon's window has slid off the screen, or a
    /// window on screen covers the whole display (an app in full screen).
    private static func menuBarHidden(itemWindow: NSWindow, screen: NSScreen) -> Bool {
        if itemWindow.frame.minY >= screen.frame.maxY - 1 || !itemWindow.occlusionState.contains(.visible) { return true }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b) else { return false }
            return rect.size == screen.frame.size
        }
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
        case .left: volume(-1)
        case .right: volume(1)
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
        case .volume:
            break   // L and R change it; A leaves the menu open
        case .disconnect(let controller):
            let back = returnTo
            close(returnFocus: true)
            if let error = Self.disconnect(controller) {
                open([Item(title: "OK", action: .cancel)], message: error, returnTo: back)
            }
        case .quitGame(let game):
            close(returnFocus: false)
            game.terminate()   // the quit Apple event, as ⌘Q sends
        case .fullScreen(let game, let enter):
            close(returnFocus: true)   // the game takes the focus back first
            setFullScreen(game, enter: enter)
        case .eject(let url):
            let back = returnTo
            close(returnFocus: true)
            eject(url, returnTo: back)
        }
    }

    // MARK: disconnecting

    /// Closes the controller's Bluetooth connection, as System Settings'
    /// Disconnect Controller does: it stays paired, and a button press brings it
    /// back. GameController doesn't say which Bluetooth device a controller is,
    /// so it is found by name among the connected devices (the controller's
    /// name is the device's: "Pro Controller"), else the one connected gamepad.
    /// Returns a message when it couldn't.
    private static func disconnect(_ controller: GCController?) -> String? {
        let connected = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter { $0.isConnected() }
        let name = controller?.vendorName
        let gamepads = connected.filter {
            $0.deviceClassMajor == UInt32(kBluetoothDeviceClassMajorPeripheral) && $0.deviceClassMinor & 0x0F == 0x02
        }
        guard let device = connected.first(where: { name != nil && $0.name == name })
                ?? (gamepads.count == 1 ? gamepads.first : nil) else {
            return "Couldn't find \(name ?? "the controller") among the Bluetooth devices"
        }
        let result = device.closeConnection()
        return result == kIOReturnSuccess ? nil : "Couldn't disconnect \(device.name ?? "the controller") (error \(result))"
    }

    // MARK: volume

    /// L (by -1) or R (by 1) while <L Volume R> is selected: one step of the
    /// default output's volume, a sixteenth as the volume keys move it.
    private func volume(_ by: Int) {
        guard isOpen, items.indices.contains(selected), case .volume = items[selected].action else { return }
        SystemVolume.step(by)
    }

    // MARK: full screen, through Accessibility (the game isn't scriptable)

    /// The game's window: its main window, else its largest standard window.
    private static func gameWindow(_ game: NSRunningApplication) -> AXUIElement? {
        let app = AXUIElementCreateApplication(game.processIdentifier)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        func string(_ w: AXUIElement, _ attr: String) -> String? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(w, attr as CFString, &v) == .success ? v as? String : nil
        }
        func area(_ w: AXUIElement) -> CGFloat {
            var v: CFTypeRef?
            var size = CGSize.zero
            if AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &v) == .success, let v {
                AXValueGetValue(v as! AXValue, .cgSize, &size)
            }
            return size.width * size.height
        }
        let standard = windows.filter { string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole }
        return (standard.isEmpty ? windows : standard).max { area($0) < area($1) }
    }

    /// Whether the game is in full screen. Read through Accessibility once it
    /// is allowed; until then, whether a window of the game fills a screen.
    static func isFullScreen(_ game: NSRunningApplication) -> Bool {
        if AXIsProcessTrusted(), let window = gameWindow(game) {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success,
               let full = value as? Bool {
                return full
            }
        }
        let screens = NSScreen.screens.map(\.frame.size)
        let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == game.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b) else { return false }
            return screens.contains(rect.size)
        }
    }

    /// Asks for the Accessibility permission the first time (macOS shows its
    /// prompt; the change happens on the next try once it is allowed).
    private func setFullScreen(_ game: NSRunningApplication, enter: Bool) {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(prompt) else { return }
        // A moment for the game to come forward before its window changes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard !game.isTerminated, let window = Self.gameWindow(game) else { return }
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, enter as CFBoolean)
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
        stand?.orderOut(nil)
        stand = nil
        statusItem.button?.highlight(false)
        _ = expandItem?(false)
    }

    /// A click in another app or window closes the menu, as a menu does.
    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        dismissPanel()
    }
}

/// A borderless panel that can take the focus and passes the menu keys on.
final class MenuPanel: NSPanel {
    enum Key { case up, down, left, right, choose, cancel }
    var onKey: ((Key) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 126: onKey?(.up)
        case 125: onKey?(.down)
        case 123: onKey?(.left)
        case 124: onKey?(.right)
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

/// The Mac's output volume.
enum SystemVolume {
    /// One step up (by 1) or down (by -1). With Accessibility allowed, presses
    /// the volume key, so macOS changes it and shows its volume indicator;
    /// otherwise sets the default output's volume directly, with no indicator.
    static func step(_ by: Int) {
        if AXIsProcessTrusted(), pressVolumeKey(up: by > 0) { return }
        askForAccessibility()
        setDirectly(by)
    }

    private static var asked = false

    /// The first time without Accessibility, shows macOS's prompt to allow it.
    private static func askForAccessibility() {
        guard !asked else { return }
        asked = true
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
    }

    /// Posts the volume up or down key's press and release, as the keyboard sends
    /// them: a system-defined event of subtype 8 (an auxiliary key), the key
    /// (NX_KEYTYPE_SOUND_UP 0, NX_KEYTYPE_SOUND_DOWN 1) in data1's high 16 bits,
    /// 0xA for down or 0xB for up in the next 8.
    private static func pressVolumeKey(up: Bool) -> Bool {
        let key = up ? 0 : 1
        for state in [0xA, 0xB] {
            guard let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                                 modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state) << 8),
                                                 timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                                 data1: (key << 16) | (state << 8), data2: -1),
                  let cg = event.cgEvent else { return false }
            cg.post(tap: .cghidEventTap)
        }
        return true
    }

    /// The default output device's main volume, as the menu bar's Sound control
    /// sets it, in the keys' sixteenths.
    private static func setDirectly(_ by: Int) {
        guard let device = defaultOutput() else { return }
        var volume = Float32(0)
        guard get(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, &volume) else { return }
        // Round to the nearest sixteenth first, so steps land where the keys' do.
        let steps = (volume * 16).rounded() + Float32(by)
        var new = min(max(steps / 16, 0), 1)
        set(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, &new)
        // Muted at the bottom, unmuted on the way up, as the keys do.
        var mute: UInt32 = new == 0 ? 1 : 0
        set(device, kAudioDevicePropertyMute, &mute)
    }

    private static func defaultOutput() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T: BitwiseCopyable>(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = address(selector)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr
    }

    @discardableResult
    private static func set<T: BitwiseCopyable>(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = address(selector)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &address),
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { return false }
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }
}
