#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
PACKAGE="${1:-$ROOT/cmd/web}"
DIST="${2:-$ROOT/dist}"
ODIN_HOME="$(odin root)"
LINK="--export-table --initial-memory=67108864 --max-memory=4294967296 -zstack-size=1048576"
rm -rf "$DIST"
mkdir -p "$DIST"
odin build "$PACKAGE" $FLAGS -target:js_wasm32 -o:"${OPT:-speed}" -out:"$DIST/zcad.wasm" -extra-linker-flags:"$LINK"
if command -v wasm-opt >/dev/null; then
	wasm-opt -O3 --all-features "$DIST/zcad.wasm" -o "$DIST/zcad.wasm"
fi
cp "$ROOT/web/index.html" "$ROOT/web/host.js" "$DIST/"
cp "$ODIN_HOME/core/sys/wasm/js/odin.js" "$ODIN_HOME/vendor/wgpu/wgpu.js" "$DIST/"
ls -l "$DIST"
