#!/bin/sh
# Builds Controller Status.app, signs it ad hoc, and installs it in ~/Applications.
# Needs the Xcode command line tools (xcode-select --install).
set -e
cd "$(dirname "$0")"
APP="build/Controller Status.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 main.swift ShareMenu.swift -o "$APP/Contents/MacOS/ControllerStatus" \
  -framework AppKit -framework GameController -framework ServiceManagement -framework QuartzCore
codesign --force --sign - "$APP"
if [ "$1" = "--install" ]; then
  pkill -x ControllerStatus 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Controller Status.app"
  cp -R "$APP" "$HOME/Applications/"
  open "$HOME/Applications/Controller Status.app"
  echo "Installed and started: ~/Applications/Controller Status.app"
else
  echo "Built: $APP (run ./build.sh --install to install and start it)"
fi
