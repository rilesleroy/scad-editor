#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
PYTHON="$(command -v python3 || command -v python)"
"$PYTHON" "$ROOT/scripts/gates.py"
