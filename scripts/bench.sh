#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

RUNS="${RUNS:-5}"
RESULT="$OUT/bench.json"
PROGRAM="$OUT/zcad"
if [ "$HOST" = windows ]; then
	PROGRAM="$PROGRAM.exe"
fi
if [ ! -x "$PROGRAM" ]; then
	"$ROOT/scripts/build.sh"
fi

entries=()
for size in 1440x900 390x844; do
	for run in $(seq "$RUNS"); do
		line="$("$PROGRAM" --script "$ROOT/scripts/bench.script" --size "$size" | grep '^frames ')"
		read -r _ frames _ total _ average _ slowest <<<"$line"
		entries+=("{\"size\":\"$size\",\"run\":$run,\"frames\":$frames,\"total_ms\":$total,\"average_ms\":$average,\"slowest_ms\":$slowest}")
		echo "$size run $run: $line"
	done
done
{
	printf '{"version":"%s","host":"%s","program_bytes":%s,"runs":[' "$VERSION" "$HOST" "$(wc -c <"$PROGRAM" | tr -d ' ')"
	(
		IFS=,
		printf '%s' "${entries[*]}"
	)
	printf ']}\n'
} >"$RESULT"
echo "wrote $RESULT"
