#!/bin/sh
# Installs Controller Status from this folder (on the OOT-Test drive) into this
# Mac's ~/Applications, starts it and turns on Open at Login. Double-click it.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/Controller Status.app"
DEST="$HOME/Applications/Controller Status.app"

echo "Installing Controller Status…"
if [ ! -d "$SRC" ]; then
  echo "Controller Status.app is missing from $HERE."
  exit 1
fi
if [ "$(uname -m)" != "arm64" ]; then
  echo "This Mac doesn't have Apple silicon; Controller Status (and the game) need it."
  exit 1
fi

pkill -x ControllerStatus 2>/dev/null && sleep 1 || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
ditto "$SRC" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

# Start it, turning on Open at Login; the app writes the result here.
STATUS="$(mktemp -t controller-status)"
open "$DEST" --args --open-at-login "$STATUS"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$STATUS" ] && break; sleep 0.5; done
LOGIN="$(cat "$STATUS" 2>/dev/null || true)"
rm -f "$STATUS"

echo
echo "Installed: $DEST"
case "$LOGIN" in
  "status 1") echo "Open at Login: on" ;;
  "") echo "Open at Login: no answer yet; right-click the menu bar icon to check it." ;;
  *) echo "Open at Login: not turned on ($LOGIN); right-click the menu bar icon to turn it on." ;;
esac
cat <<'MSG'

The controller icon appears in the menu bar while a controller is connected.
Press Capture on a Switch controller for the game menu.

Full Screen in that menu needs Accessibility permission: macOS asks the first
time you choose it. Allow Controller Status in System Settings → Privacy &
Security → Accessibility, then choose Full Screen again.

You can close this window.
MSG
