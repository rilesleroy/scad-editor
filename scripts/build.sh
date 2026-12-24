#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
MODE="${OPT:-speed}"
BUILD_FLAGS=($FLAGS "-o:$MODE" "-define:ZCAD_VERSION=$VERSION")

case "$HOST" in
linux)
	odin build "$ROOT/cmd/zcad" "${BUILD_FLAGS[@]}" -out:"$OUT/zcad" ${LINK:+"-extra-linker-flags:$LINK"}
	"$OUT/zcad" --version
	;;
macos)
	APP="$OUT/ZCAD.app/Contents"
	rm -rf "$OUT/ZCAD.app"
	mkdir -p "$APP/MacOS" "$APP/Resources"
	odin build "$ROOT/cmd/zcad" "${BUILD_FLAGS[@]}" -out:"$APP/MacOS/ZCAD" -minimum-os-version:12.0 ${LINK:+"-extra-linker-flags:$LINK"}
	sed "s/@VERSION@/$VERSION/g" "$ROOT/scripts/macos.plist" >"$APP/Info.plist"
	plutil -lint "$APP/Info.plist"
	codesign --force --sign "${ZCAD_IDENTITY:--}" --options runtime --entitlements "$ROOT/scripts/macos.entitlements.plist" "$OUT/ZCAD.app"
	ln -sf ZCAD.app/Contents/MacOS/ZCAD "$OUT/zcad"
	"$OUT/zcad" --version
	;;
windows)
	odin build "$ROOT/cmd/zcad" "${BUILD_FLAGS[@]}" -out:"$OUT/zcad.exe" -subsystem:windows
	cp "$(odin root)/vendor/sdl3/SDL3.dll" "$OUT/"
	"$OUT/zcad.exe" --version
	;;
esac
