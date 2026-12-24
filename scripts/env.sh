set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && (pwd -W 2>/dev/null || pwd))"
case "$(uname -s)" in
Darwin) HOST=macos ;;
Linux) HOST=linux ;;
*) HOST=windows ;;
esac
DEPS="${ZCAD_DEPS:-$ROOT/build/deps}"
if [ -d "$DEPS/odin" ]; then
	PATH="$(cd "$DEPS/odin" && pwd):$PATH"
fi
export PATH
SOURCE="${ZCAD_SOURCE:-$ROOT/src}"
FLAGS="-collection:z=$SOURCE -vet -strict-style"
VERSION="${ZCAD_VERSION:-0.1.0}"
OUT="$ROOT/build"
SDL="$DEPS/sdl-$HOST"
LINK=""
if [ -f "$SDL/link.txt" ]; then
	LINK="-L$SDL/lib $(cat "$SDL/link.txt")"
fi
mkdir -p "$OUT"
