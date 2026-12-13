# Controller Status

A tiny macOS menu bar app that shows a 🎮 icon while a game controller is connected and hides it when none is.

- **Hover** over the icon: it slides open to the left and shows each controller's battery, drawn inside a battery outline, iPhone style. While you hover it refreshes every 2 seconds.
- **Low battery:** at 20% or below (and not charging), the battery turns red and the icon stays open by itself, so you notice without hovering.
- **Charging:** a ⚡ appears next to the battery.
- **Left-click:** opens System Settings → Game Controllers.
- **Right-click** (or Control-click): lists the connected controllers and their battery, plus **Open at Login** and **Quit**.
- **Capture button** (Switch controllers): opens a small menu below the icon, with **Cancel** selected and the focus taken from every other window. While it is open the icon slides open to show the battery, as on hover, and closes again with the menu. **Disconnect Controller** is always the top item: it disconnects the controller that pressed Capture, as **Disconnect Controller** in System Settings → Game Controllers does (it stays paired; press a button to reconnect). macOS asks for Bluetooth permission the first time. Below it:
  - while *Ocarina of Time* is running: **Quit Game** (the same as ⌘Q), **Full Screen** (**Exit Full Screen** when it already is) or **Cancel** (back to the game);
  - otherwise, while the **OOT-Test** drive is plugged in: **Eject OOT-Test** or **Cancel**;
  - otherwise just **Cancel**.

  Move with the d-pad or left stick, choose with **A**; **B** or Capture again cancels. The arrow keys, Return, Escape and the mouse work too. While the menu bar is hidden (an app in full screen), a controller icon appears where the menu bar icon sits, so the menu still drops down from it.

  **Full Screen needs Accessibility permission** (System Settings → Privacy & Security → Accessibility); macOS asks the first time. The app is signed ad hoc, so every rebuild is a new app to macOS: after `./build.sh --install`, remove **Controller Status** from that list with − and add `~/Applications/Controller Status.app` again with +. A switch that shows on but belongs to an older build does nothing. The game and drive are matched in `ShareMenu.swift` (`gameBundleID`, `driveName`). To try the menu without the controller: `kill -USR1 $(pgrep -x ControllerStatus)`.

It works with any controller macOS supports (it appears in System Settings → Game Controllers): Nintendo Switch Pro Controller, Xbox, PlayStation and others. Several controllers show side by side. A controller that doesn't report its battery shows a dash.

## Requirements

- macOS 14 or later
- Xcode or the Xcode command line tools (`xcode-select --install`), for `swiftc`

## Build and install

```sh
git clone https://github.com/treversmith071/controller-status.git
cd controller-status
./build.sh --install
```

This builds the app, signs it ad hoc, copies it to `~/Applications/Controller Status.app` and starts it. Run `./build.sh` without `--install` to only build into `build/`.

### On another Mac, from the OOT-Test drive

`./build.sh --drive` builds the app and copies it, with `installer/Install Controller Status.command`, into a **Controller Status** folder on the OOT-Test drive (or `./build.sh --drive /Volumes/<other>`). On another Mac with Apple silicon, double-click **Install Controller Status.command** on the drive: it opens Terminal, installs the app in that Mac's `~/Applications`, starts it and turns on Open at Login. Full Screen then asks for Accessibility permission there the first time. Run `./build.sh --drive` again after a change so the drive's copy keeps up.

The icon appears only while a controller is connected. To have it start after a restart, right-click the icon and choose **Open at Login**, or run:

```sh
open ~/Applications/"Controller Status.app" --args --open-at-login /tmp/controller-status-login.txt
```

## How it works

Two Swift files, `main.swift` and `ShareMenu.swift` (the Capture menu), with no dependencies beyond Apple's frameworks:

- **GameController** for connect and disconnect notifications and battery levels (`GCController.battery`).
- **AppKit** for the menu bar item. The icon sits pinned at the item's left; on hover the item widens, frame by frame in step with the display, and the battery fades in. The pointer is tracked while expanded, because the item moves under it as it widens.
- **ServiceManagement** for Open at Login.
- **IOBluetooth** for Disconnect Controller: it closes the Bluetooth connection of the connected device with the controller's name (GameController doesn't say which Bluetooth device a controller is).
- The Capture menu is a borderless panel drawn like a menu (an `NSMenu` can't be driven by a controller). It is a background app, so `NSApp.activate` is refused (cooperative activation); it asks Launch Services to open itself instead, which brings it forward.

It runs as a menu bar–only app (no Dock icon) and checks the battery every 30 seconds in the background.

## Uninstall

Right-click the icon → **Quit Controller Status**, turn off Open at Login (System Settings → General → Login Items), then delete `~/Applications/Controller Status.app`.
