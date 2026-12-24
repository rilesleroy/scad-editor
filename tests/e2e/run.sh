#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/env.sh"
SCRIPTS="$ROOT/tests/e2e"
PROGRAM="${ZCAD:-$OUT/zcad}"
RESULT="${1:-$OUT/e2e}"
ONLY="${2:-}"
SCALE="${SCALE:-1}"
WIDE="$((1440 * SCALE))x$((900 * SCALE))"
rm -rf "${RESULT:?}/${ONLY:-}"
mkdir -p "$RESULT"
RESULT="$(cd "$RESULT" && pwd)"
failures=0

play() {
	local name="$1" script="$2" size="$3" scale="$4"
	shift 4
	mkdir -p "$RESULT/$name"
	(cd "$RESULT/$name" && "$PROGRAM" "$@" --script "$SCRIPTS/$script.script" --screenshot "$RESULT/$name/last.png" --size "$size" --scale "$scale")
}

check() {
	local text="$1"
	shift
	if "$@"; then
		echo "pass $text"
	else
		echo "FAIL $text"
		failures=$((failures + 1))
	fi
}

differs() {
	! cmp -s "$1" "$2"
}

lacks() {
	[ -s "$2" ] && ! grep -q "$1" "$2"
}

wanted() {
	[ -z "$ONLY" ] || [ "$ONLY" = "$1" ]
}

if wanted create; then
	play create create "$WIDE" "$SCALE"
	check "a sentence makes the box" grep -q "box(\[20, 10, 5\]" "$RESULT/create/Untitled.z"
	check "a sentence drills the hole" grep -Eq "cylinder\((r=)?1.5" "$RESULT/create/Untitled.z"
	check "undo changes the picture" differs "$RESULT/create/created.png" "$RESULT/create/undone.png"
	play create/undone create_undone "$WIDE" "$SCALE"
	check "undo keeps the box" grep -q "box(\[20, 10, 5\]" "$RESULT/create/undone/Untitled.z"
	check "undo takes the hole away" lacks "cylinder" "$RESULT/create/undone/Untitled.z"
fi

if wanted slider; then
	play slider slider "$WIDE" "$SCALE"
	check "a drag moves the slider" differs "$RESULT/slider/adjust.png" "$RESULT/slider/slid.png"
	check "the drag reaches the model" grep -q "param width(60" "$RESULT/slider/Flange_hub.z"
	check "undo changes the picture" differs "$RESULT/slider/slid.png" "$RESULT/slider/undone.png"
	play slider/undone slider_undone "$WIDE" "$SCALE"
	check "one undo takes the whole drag back" grep -q "param width(46" "$RESULT/slider/undone/Flange_hub.z"
fi

if wanted views; then
	play views views "$WIDE" "$SCALE"
	check "each view has its own picture" differs "$RESULT/views/ast.png" "$RESULT/views/pcb.png"
fi

if wanted previous; then
	play previous previous "$WIDE" "$SCALE"
	check "a new project replaces the picture" differs "$RESULT/previous/kept.png" "$RESULT/previous/back.png"
	check "the menu brings the previous project back" grep -q "box(\[20, 10, 5\]" "$RESULT/previous/Flange_hub.z"
fi

if wanted phone; then
	play phone phone 780x1688 2
	check "a tap selects on a phone" differs "$RESULT/phone/start.png" "$RESULT/phone/selected.png"
fi

for path in "$ROOT"/assets/examples/*.z; do
	name="$(basename "$path" .z)"
	if wanted "$name"; then
		play "$name" open "$WIDE" "$SCALE" "$path"
		play "$name/again" reopen "$WIDE" "$SCALE" "$RESULT/$name/$name.zcad"
		check "$name saves and opens equal" cmp "$RESULT/$name/$name.z" "$RESULT/$name/again/$name.z"
	fi
done

if [ "$failures" -gt 0 ]; then
	echo "$failures end to end checks failed"
	exit 1
fi
echo "end to end checks passed"
