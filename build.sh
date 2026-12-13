#!/bin/sh
# Builds Controller Status.app, signs it ad hoc, and installs it in ~/Applications
# (--install) or copies it with its installer to the OOT-Test drive (--drive).
# Needs the Xcode command line tools (xcode-select --install).
set -e
cd "$(dirname "$0")"
APP="build/Controller Status.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 main.swift ShareMenu.swift -o "$APP/Contents/MacOS/ControllerStatus" \
  -framework AppKit -framework GameController -framework ServiceManagement -framework QuartzCore \
  -framework CoreAudio -framework AudioToolbox -framework IOBluetooth
codesign --force --sign - "$APP"
if [ "$1" = "--drive" ]; then
  # The installer folder on the OOT-Test drive: the app and a double-click
  # installer for other Macs (installer/Install Controller Status.command).
  DRIVE="${2:-/Volumes/OOT-Test}"
  [ -d "$DRIVE" ] || { echo "No drive at $DRIVE"; exit 1; }
  OUT="$DRIVE/Controller Status"
  mkdir -p "$OUT"
  rm -rf "$OUT/Controller Status.app"
  ditto "$APP" "$OUT/Controller Status.app"
  cp "installer/Install Controller Status.command" "$OUT/"
  chmod +x "$OUT/Install Controller Status.command"
  echo "Copied to $OUT: double-click Install Controller Status.command on another Mac"
elif [ "$1" = "--install" ]; then
  pkill -x ControllerStatus 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Controller Status.app"
  cp -R "$APP" "$HOME/Applications/"
  open "$HOME/Applications/Controller Status.app"
  echo "Installed and started: ~/Applications/Controller Status.app"
else
  echo "Built: $APP (run ./build.sh --install to install and start it)"
fi
