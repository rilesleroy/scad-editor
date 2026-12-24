#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

KIND="${1:-simulator}"
BUNDLE="${ZCAD_BUNDLE:-app.zcad.editor}"
MINIMUM=16.0
case "$KIND" in
simulator)
	SUBTARGET=iphonesimulator
	SDK=iphonesimulator
	PLATFORM=iPhoneSimulator
	TRIPLE="arm64-apple-ios$MINIMUM-simulator"
	WGPU=wgpu-ios-aarch64-simulator-release
	;;
device)
	SUBTARGET=iphone
	SDK=iphoneos
	PLATFORM=iPhoneOS
	TRIPLE="arm64-apple-ios$MINIMUM"
	WGPU=wgpu-ios-aarch64-release
	;;
*)
	echo "usage: build_ios.sh [simulator|device]" >&2
	exit 2
	;;
esac

WORK="$OUT/ios-$KIND"
APP="$WORK/ZCAD.app"
OBJECTS="$WORK/objects"
rm -rf "$WORK"
mkdir -p "$APP" "$OBJECTS"

fill() {
	sed -e "s/@BUNDLE@/$BUNDLE/g" -e "s/@VERSION@/$VERSION/g" -e "s/@PLATFORM@/$PLATFORM/g" \
		-e "s/@SDK@/$SDK/g" -e "s/@MINIMUM@/$MINIMUM/g" "$1" >"$2"
}

odin build "$ROOT/cmd/zcad" $FLAGS -o:"${OPT:-speed}" -define:ZCAD_VERSION="$VERSION" \
	-target:darwin_arm64 -subtarget:"$SUBTARGET" -minimum-os-version:"$MINIMUM" \
	-build-mode:obj -out:"$OBJECTS/zcad.o"

if [ "${OBJECTS_ONLY:-}" = 1 ]; then
	exit 0
fi

SDL_IOS="$DEPS/sdl-ios-$KIND"
WGPU_LIB="$(odin root)/vendor/wgpu/lib/$WGPU/lib/libwgpu_native.a"
SDK_PATH="$(xcrun --sdk "$SDK" --show-sdk-path)"
ENTITLEMENTS="$WORK/entitlements.plist"
SECTIONS=()
if [ "$KIND" = simulator ]; then
	fill "$ROOT/ios/simulator.entitlements.plist" "$ENTITLEMENTS"
	SECTIONS=(-Wl,-sectcreate,__TEXT,__entitlements,"$ENTITLEMENTS")
	if xcrun derq query -f xml -i "$ENTITLEMENTS" -o "$ENTITLEMENTS.der" --raw; then
		SECTIONS+=(-Wl,-sectcreate,__TEXT,__ents_der,"$ENTITLEMENTS.der")
	fi
fi

FRAMEWORKS=()
for name in UIKit Foundation CoreFoundation CoreGraphics QuartzCore Metal AVFoundation AudioToolbox Speech Security UniformTypeIdentifiers; do
	FRAMEWORKS+=(-framework "$name")
done

xcrun --sdk "$SDK" clang -target "$TRIPLE" -isysroot "$SDK_PATH" -o "$APP/ZCAD" \
	"$OBJECTS"/*.o "$SDL_IOS/lib/libSDL3.a" "$WGPU_LIB" \
	$(cat "$SDL_IOS/link.txt") "${FRAMEWORKS[@]}" -lobjc -lc++ -Wl,-dead_strip \
	${SECTIONS[@]+"${SECTIONS[@]}"}

fill "$ROOT/ios/Info.plist" "$APP/Info.plist"
plutil -convert binary1 "$APP/Info.plist"
printf 'APPL????' >"$APP/PkgInfo"
python3 "$ROOT/ios/icon.py" "$APP"

if [ "$KIND" = simulator ]; then
	codesign --force --sign - "$APP"
elif [ -n "${ZCAD_PROFILE:-}" ]; then
	cp "$ZCAD_PROFILE" "$APP/embedded.mobileprovision"
	security cms -D -i "$ZCAD_PROFILE" >"$WORK/profile.plist"
	/usr/libexec/PlistBuddy -x -c "Print :Entitlements" "$WORK/profile.plist" >"$ENTITLEMENTS"
	codesign --force --sign "${ZCAD_IDENTITY:?set ZCAD_IDENTITY to a signing identity}" --entitlements "$ENTITLEMENTS" "$APP"
else
	codesign --force --sign - "$APP"
	echo "signed ad hoc: set ZCAD_PROFILE and ZCAD_IDENTITY to install on a device"
fi
codesign --verify --strict "$APP"

if [ "$KIND" = device ]; then
	rm -rf "$WORK/Payload" "$WORK/ZCAD.ipa"
	mkdir "$WORK/Payload"
	cp -R "$APP" "$WORK/Payload/"
	(cd "$WORK" && zip -qry ZCAD.ipa Payload)
fi
xcrun vtool -show-build "$APP/ZCAD"
ls -l "$APP"
