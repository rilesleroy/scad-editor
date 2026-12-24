#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
"$ROOT/scripts/build_web.sh" "$ROOT/tests/web/store" "$OUT/web-store"
node "$ROOT/tests/web/page.js"
node "$ROOT/tests/web/store.js"
node "$ROOT/tests/web/frame.js"
