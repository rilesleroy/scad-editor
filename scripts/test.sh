#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
export ROOT FLAGS OUT LINK
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"
LOGS="$OUT/tests"
rm -rf "$LOGS"
mkdir -p "$LOGS"
if [ "$HOST" = windows ]; then
	cp "$(odin root)/vendor/sdl3/SDL3.dll" "$LOGS/"
fi

run_package() {
	local folder="$1" name code=0
	name="$(basename "$folder")"
	local started=$SECONDS
	odin test "$folder" $FLAGS ${TEST_FLAGS:-} ${LINK:+"-extra-linker-flags:$LINK"} -out:"$OUT/tests/$name.exe" >"$OUT/tests/$name.log" 2>&1 || code=$?
	if [ "$code" -eq 0 ]; then
		echo "pass $name $((SECONDS - started))s"
	else
		echo "FAIL $name $((SECONDS - started))s"
		cat "$OUT/tests/$name.log"
	fi
	return "$code"
}
export -f run_package

packages=()
for folder in "$ROOT"/tests/*/; do
	folder="${folder%/}"
	if compgen -G "$folder/*.odin" >/dev/null; then
		if [ $# -eq 0 ] || [[ " $* " == *" $(basename "$folder") "* ]]; then
			packages+=("$folder")
		fi
	fi
done
if [ ${#packages[@]} -eq 0 ]; then
	echo "no test packages found"
	exit 1
fi
printf '%s\0' "${packages[@]}" | xargs -0 -n 1 -P "$JOBS" bash -c 'set -euo pipefail; run_package "$1"' run
echo "${#packages[@]} test packages passed"
