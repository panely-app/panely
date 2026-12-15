#!/bin/zsh
# Builds the Release app, signs it and installs it into /Applications.
#   scripts/install-local.sh          build and install
#   scripts/install-local.sh --open   ...and open it afterwards
# Override the name or place with APP_NAME=... and DEST_DIR=...
# Signing: put your Apple team ID in DEVELOPMENT_TEAM (or in a .devteam file, which git ignores) to sign
# with your Apple Development certificate; without one the app is signed ad hoc, which runs on this Mac only.
set -euo pipefail
cd "${0:A:h}/.."

APP_NAME=${APP_NAME:-Panely}
DEST_DIR=${DEST_DIR:-/Applications}
DEST="$DEST_DIR/$APP_NAME.app"
DERIVED=.build/local-install
TEAM=${DEVELOPMENT_TEAM:-$(cat .devteam 2>/dev/null || true)}
if [[ -n "$TEAM" ]]; then
  SIGNING=(DEVELOPMENT_TEAM="$TEAM")
else
  SIGNING=(DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-)
fi

command -v xcodegen >/dev/null && xcodegen generate >/dev/null
xcodebuild -project Panely.xcodeproj -scheme Panely -configuration Release \
  -destination 'platform=macOS' -skipPackagePluginValidation \
  -derivedDataPath "$DERIVED" "${SIGNING[@]}" build > "$DERIVED.log" 2>&1 \
  || { echo "Build failed, see $DERIVED.log"; grep 'error:' "$DERIVED.log" | head; exit 1; }

# Quit the installed copy first (its terminals keep running in the terminal server).
# The pattern ends in $ so the terminal server next to it is not matched. QUIT_RUNNING=0 skips this.
APP_PATTERN="$DEST/Contents/MacOS/Panely\$"
if [[ "${QUIT_RUNNING:-1}" == "1" ]] && pgrep -f "$APP_PATTERN" >/dev/null; then
  pkill -TERM -f "$APP_PATTERN" || true
  for _ in {1..40}; do pgrep -f "$APP_PATTERN" >/dev/null || break; sleep 0.25; done
fi

rm -rf "$DEST"
cp -R "$DERIVED/Build/Products/Release/Panely.app" "$DEST"
codesign --verify --deep --strict "$DEST"
echo "Installed $DEST"
echo "Signed as: $(codesign -dvv "$DEST" 2>&1 | grep -E '^Authority' | head -1 | cut -d= -f2)"
echo "Terminal server: $DEST/Contents/MacOS/PanelyTerminalServer (give this one Full Disk Access once)"

[[ "${1:-}" == "--open" ]] && open "$DEST"
exit 0
