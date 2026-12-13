// Controller Status: a menu bar icon that appears while a game controller is
// connected and disappears when none is. Hovering anywhere over its menu bar
// slot widens it to the left and reveals the live battery level. Left click
// opens System Settings > Game Controllers; right click (or Control-click)
// shows a small menu. Capture on a Switch controller opens ShareMenu, and the
// item widens to show the battery while that menu is open.
import AppKit
import GameController
import ServiceManagement

final class AppDelegate: NSResponder, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var shareMenu: ShareMenu!
    private let captureSignal = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    private let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Game-Controller-Settings.extension")!

    // Layout: the icon is pinned to the item's left edge and never moves inside
    // it; the label sits to its right and is revealed as the item widens.
    private let collapsedWidth: CGFloat = 28
    /// Space between the controller glyph and the battery; matches the gap
    /// macOS leaves between menu bar items, so the two look evenly spaced.
    private let batteryGap: CGFloat = 9
    private let iconView = NSImageView()
    private let label = NSImageView()

    // Hover and animation state.
    private var hovering = false
    private var hoverPoll: Timer?
    private var liveTimer: Timer?
    private var link: CADisplayLink?
    private var animFrom: CGFloat = 0, animTo: CGFloat = 0
    private var labelFrom: CGFloat = 0, labelTo: CGFloat = 0
    private var animStart: CFTimeInterval = 0
    private let animDuration: CFTimeInterval = 0.22
    private var animDone: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: collapsedWidth)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(clicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.title = ""
        button.image = nil
        shareMenu = ShareMenu(statusItem: statusItem)
        shareMenu.expandItem = { [weak self] open in
            guard let self else { return 0 }
            self.menuOpen = open
            return self.updateExpansion()
        }

        let container = NSView(frame: button.bounds)
        container.autoresizingMask = [.width, .height]
        button.addSubview(container)

        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: "Game controller connected")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        iconView.image = image
        iconView.contentTintColor = .labelColor
        iconView.imageScaling = .scaleNone
        iconView.frame = NSRect(x: 0, y: 0, width: collapsedWidth, height: button.bounds.height)
        iconView.autoresizingMask = [.height]
        container.addSubview(iconView)

        label.alphaValue = 0
        label.imageScaling = .scaleNone
        label.contentTintColor = .labelColor
        container.addSubview(label)

        // Hover starts anywhere in the item's whole slot (full menu bar height).
        button.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil))

        GCController.shouldMonitorBackgroundEvents = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refresh), name: .GCControllerDidConnect, object: nil)
        nc.addObserver(self, selector: #selector(refresh), name: .GCControllerDidDisconnect, object: nil)
        GCController.startWirelessControllerDiscovery {}
        GCController.stopWirelessControllerDiscovery()
        refresh()

        // For trying the Capture menu without the controller:
        // kill -USR1 $(pgrep -x ControllerStatus)
        signal(SIGUSR1, SIG_IGN)
        captureSignal.setEventHandler { [weak self] in self?.shareMenu.capturePressed() }
        captureSignal.resume()

        // `--open-at-login <status file>`: the same as choosing Open at Login in
        // the menu, for turning it on from Terminal; writes the result.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open-at-login") {
            var result: String
            do {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
                result = "status \(SMAppService.mainApp.status.rawValue)"
            } catch {
                result = "error \(error.localizedDescription)"
            }
            if i + 1 < args.count { try? result.write(toFile: args[i + 1], atomically: true, encoding: .utf8) }
        }

        // Check the battery in the background so a low one shows by itself.
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.updateExpansion()
        }
    }

    @objc private func refresh() {
        DispatchQueue.main.async {
            let controllers = GCController.controllers()
            self.statusItem.isVisible = !controllers.isEmpty
            controllers.forEach(self.shareMenu.attach)
            if controllers.isEmpty { self.shareMenu.close(returnFocus: true) }
            if controllers.isEmpty { self.collapseNow() } else { self.updateExpansion() }
        }
    }

    // MARK: battery glyphs

    /// One reading per controller: level 0...1, or nil when not reported.
    private func readings() -> [(level: Float?, charging: Bool)] {
        GCController.controllers().map { c in
            guard let b = c.battery, b.batteryState != .unknown || b.batteryLevel > 0 else { return (nil, false) }
            return (b.batteryLevel, b.batteryState == .charging)
        }
    }

    /// A battery outline with the percentage inside, like the iPhone's.
    private func batteryImage(level: Float?, charging: Bool) -> (NSImage, Bool) {
        let text = level.map { "\(Int(($0 * 100).rounded()))" } ?? "—"
        let low = (level ?? 1) <= 0.2 && !charging
        let font = NSFont.systemFont(ofSize: 11, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: low ? NSColor.systemRed : NSColor.black]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let bodyW = max(28, ceil(textSize.width) + 8), bodyH: CGFloat = 15
        let nubW: CGFloat = 2.5, boltW: CGFloat = charging ? 10 : 0
        let size = NSSize(width: bodyW + nubW + 1 + boltW, height: bodyH + 1)
        let image = NSImage(size: size, flipped: false) { _ in
            let color = low ? NSColor.systemRed : NSColor.black
            color.set()
            let body = NSRect(x: 0.5, y: 0.5, width: bodyW, height: bodyH)
            let outline = NSBezierPath(roundedRect: body, xRadius: 4, yRadius: 4)
            outline.lineWidth = 1
            outline.stroke()
            NSBezierPath(roundedRect: NSRect(x: bodyW + 1, y: 0.5 + bodyH / 2 - 3, width: nubW, height: 6),
                         xRadius: 1, yRadius: 1).fill()
            (text as NSString).draw(at: NSPoint(x: 0.5 + (bodyW - textSize.width) / 2,
                                                y: 0.5 + (bodyH - textSize.height) / 2), withAttributes: attrs)
            if charging, let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Charging")?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .bold)) {
                let r = NSRect(x: bodyW + nubW + 3, y: (bodyH + 1 - bolt.size.height) / 2,
                               width: bolt.size.width, height: bolt.size.height)
                bolt.draw(in: r)
            }
            return true
        }
        image.isTemplate = !low
        image.accessibilityDescription = level.map { "Battery \(Int(($0 * 100).rounded())) percent" } ?? "Battery not reported"
        return (image, low)
    }

    /// Draws every controller's battery side by side and returns the item width.
    private func setLabel() -> CGFloat {
        let images = readings().map { batteryImage(level: $0.level, charging: $0.charging).0 }
        let gap: CGFloat = 5
        let total = NSSize(width: images.reduce(0) { $0 + $1.size.width } + gap * CGFloat(max(0, images.count - 1)),
                           height: images.map { $0.size.height }.max() ?? 14)
        let combined = NSImage(size: total, flipped: false) { _ in
            var x: CGFloat = 0
            for img in images {
                img.draw(in: NSRect(x: x, y: (total.height - img.size.height) / 2, width: img.size.width, height: img.size.height))
                x += img.size.width + gap
            }
            return true
        }
        combined.isTemplate = images.allSatisfy { $0.isTemplate }
        label.image = combined
        let h = statusItem.button?.bounds.height ?? 22
        label.frame = NSRect(x: collapsedWidth - 1 + batteryGap, y: round((h - total.height) / 2), width: total.width, height: total.height)
        return collapsedWidth - 1 + batteryGap + total.width
    }


    // MARK: expansion: on hover, while the Capture menu is open, and held open while a battery is low

    /// At or below this level, and not charging, the battery stays shown.
    private let lowLevel: Float = 0.2
    private var expanded = false
    /// The Capture menu is open: the battery shows until it closes.
    private var menuOpen = false
    private var batteryTimer: Timer?

    private var batteryLow: Bool {
        readings().contains { r in
            guard let level = r.level else { return false }
            return level <= lowLevel && !r.charging
        }
    }

    override func mouseEntered(with event: NSEvent) { beginHover() }
    override func mouseExited(with event: NSEvent) { /* handled by the poll, which survives resizing */ }

    private func beginHover() {
        guard !hovering else { return }
        hovering = true

        // While hovered, follow the pointer ourselves: the item moves under it
        // as it widens, and the system's exit events are unreliable then.
        hoverPoll?.invalidate()
        hoverPoll = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            self?.checkPointer()
        }
        RunLoop.main.add(hoverPoll!, forMode: .common)

        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateExpansion()
        }
        updateExpansion()
    }

    private func checkPointer() {
        guard let window = statusItem.button?.window else { return }
        // The item's slot, a little wider at the sides, from the top of the
        // screen to the bottom of the menu bar.
        var slot = window.frame.insetBy(dx: -2, dy: 0)
        slot.size.height += 2
        slot.origin.y -= 2
        if !slot.contains(NSEvent.mouseLocation) { endHover() }
    }

    private func endHover() {
        guard hovering else { return }
        hovering = false
        hoverPoll?.invalidate(); hoverPoll = nil
        liveTimer?.invalidate(); liveTimer = nil
        updateExpansion()
    }

    /// Shows the battery while hovered, while the Capture menu is open or while
    /// any controller is low; otherwise shows the icon alone. Also redraws the
    /// level when shown. Returns the width the item is heading to.
    @discardableResult
    private func updateExpansion() -> CGFloat {
        let want = !GCController.controllers().isEmpty && (hovering || menuOpen || batteryLow)
        if want {
            let width = setLabel()
            if !expanded {
                expanded = true
                animate(width: width, labelAlpha: 1)
            } else if link == nil {
                statusItem.length = width
            } else {
                animTo = width
            }
            return width
        } else if expanded {
            expanded = false
            animate(width: collapsedWidth, labelAlpha: 0)
        }
        return collapsedWidth
    }

    private func collapseNow() {
        hovering = false
        expanded = false
        hoverPoll?.invalidate(); hoverPoll = nil
        liveTimer?.invalidate(); liveTimer = nil
        link?.invalidate(); link = nil
        label.alphaValue = 0
        statusItem.length = collapsedWidth
    }

    // MARK: animation, in step with the display

    private func animate(width: CGFloat, labelAlpha: CGFloat) {
        animFrom = statusItem.length
        animTo = width
        labelFrom = label.alphaValue
        labelTo = labelAlpha
        animStart = CACurrentMediaTime()
        if link == nil, let button = statusItem.button {
            let l = button.displayLink(target: self, selector: #selector(step(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    @objc private func step(_ l: CADisplayLink) {
        let x = min(1, (CACurrentMediaTime() - animStart) / animDuration)
        let eased = CGFloat(1 - pow(1 - x, 3))   // ease-out cubic
        statusItem.length = (animFrom + (animTo - animFrom) * eased).rounded()
        label.alphaValue = labelFrom + (labelTo - labelFrom) * eased
        if x >= 1 {
            l.invalidate()
            link = nil
            statusItem.length = animTo
        }
    }

    // MARK: clicks and menu

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            NSWorkspace.shared.open(settingsURL)
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        for c in GCController.controllers() {
            let level = c.battery.map { $0.batteryState == .unknown && $0.batteryLevel == 0 ? "battery not reported" : "\(Int(($0.batteryLevel * 100).rounded()))%" } ?? "battery not reported"
            let item = NSMenuItem(title: "\(c.vendorName ?? "Controller") — \(level)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Game Controllers Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Controller Status", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openSettings() { NSWorkspace.shared.open(settingsURL) }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
