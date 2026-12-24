#!/bin/bash
# Build Grove on a Mac and open the demo.
#   macos/demo.sh           build, then open bin/Grove.app
#   macos/demo.sh --build   build only
set -euo pipefail
cd "$(dirname "$0")/.."

ODIN="${GROVE_ODIN:-$(command -v odin || true)}"
if [ -z "$ODIN" ]; then
	if ! command -v brew >/dev/null; then echo "Install Odin first: https://odin-lang.org/docs/install" >&2; exit 1; fi
	echo "Installing Odin with Homebrew"
	brew install odin
	ODIN="$(brew --prefix)/bin/odin"
fi

APP=bin/Grove.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
"$ODIN" build src -out:bin/grove -o:speed
cp bin/grove "$APP/Contents/MacOS/grove"
cp macos/Info.plist "$APP/Contents/Info.plist"
cp demo/orchard.grove "$APP/Contents/Resources/orchard.grove"
codesign --force --sign - "$APP" 2>/dev/null || true
echo "Built $APP"

if [ "${1:-}" != "--build" ]; then open "$APP"; fi
