set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLAGS="-collection:z=$ROOT/src -vet -strict-style"
OUT="$ROOT/build"
mkdir -p "$OUT"
