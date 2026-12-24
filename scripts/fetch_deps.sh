#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

ODIN_TAG=dev-2026-12
WGPU_TAG=v29.0.1.1
SDL_TAG=3.4.22
ODIN_URL="https://github.com/odin-lang/Odin/releases/download/$ODIN_TAG"
WGPU_URL="https://github.com/gfx-rs/wgpu-native/releases/download/$WGPU_TAG"
SDL_URL="https://github.com/libsdl-org/SDL/releases/download/release-$SDL_TAG"

checksum() {
	case "$1" in
	odin-linux-amd64-dev-2026-12.tar.gz) echo ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01 ;;
	odin-macos-arm64-dev-2026-12.tar.gz) echo bb143e9cfcab34212fe431d40d8b728d75e6d1fd6491d7c0fa91cf97e07ec1fe ;;
	odin-windows-amd64-dev-2026-12.zip) echo d2eb99e47200927217e45a7be8de807178bf635111ff43041795290fa2ddaea8 ;;
	wgpu-linux-x86_64-release.zip) echo 95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a ;;
	wgpu-macos-aarch64-release.zip) echo a5797a37b1adf720bcd5dcffb291edbbd5b7b14be0a3874c28e6393a655a7a3e ;;
	wgpu-ios-aarch64-release.zip) echo e36c9913b9e5095a530fa9121c50b16a4e3dd020e1eebf601f2f47ce24d56941 ;;
	wgpu-ios-aarch64-simulator-release.zip) echo 750e706765bef3744313745194774d095c916fc21d2a0e7d4d7b0bc4d0c92789 ;;
	wgpu-windows-x86_64-msvc-release.zip) echo 7e67d7445c42aeb85e30f88930fd8d7d83ee769e3390aeb1ada75ebf3cf78132 ;;
	SDL3-3.4.22.tar.gz) echo 60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427 ;;
	SDL3-devel-3.4.22-VC.zip) echo 8e2abf2c6a0d91593b1cc9af6da5368f916da7fc8defae1bb1921247ba30954b ;;
	*)
		echo "no checksum is recorded for $1" >&2
		return 1
		;;
	esac
}

digest() {
	if command -v sha256sum >/dev/null; then
		sha256sum "$1" | cut -d ' ' -f 1
	else
		shasum -a 256 "$1" | cut -d ' ' -f 1
	fi
}

download() {
	local base="$1" name="$2" wanted actual
	wanted="$(checksum "$name")"
	mkdir -p "$DEPS/archives"
	if [ ! -f "$DEPS/archives/$name" ]; then
		echo "downloading $name" >&2
		curl --fail --silent --show-error --location --retry 5 --output "$DEPS/archives/$name.part" "$base/$name"
		mv "$DEPS/archives/$name.part" "$DEPS/archives/$name"
	fi
	actual="$(digest "$DEPS/archives/$name")"
	if [ "$actual" != "$wanted" ]; then
		rm -f "$DEPS/archives/$name"
		echo "$name has checksum $actual, expected $wanted" >&2
		return 1
	fi
}

unzip_into() {
	if command -v unzip >/dev/null; then
		unzip -q "$1" -d "$2"
	else
		"$SYSTEMROOT/System32/tar.exe" -xf "$1" -C "$2"
	fi
}

unpack() {
	local archive="$1" target="$2" strip="$3" stage
	stage="$target.stage"
	rm -rf "$stage" "$target"
	mkdir -p "$stage"
	case "$archive" in
	*.zip) unzip_into "$DEPS/archives/$archive" "$stage" ;;
	*) tar -xzf "$DEPS/archives/$archive" -C "$stage" ;;
	esac
	if [ "$strip" = yes ]; then
		mv "$stage"/* "$target"
		rmdir "$stage"
	else
		mv "$stage" "$target"
	fi
}

fetch_odin() {
	local archive
	case "$HOST" in
	linux) archive="odin-linux-amd64-$ODIN_TAG.tar.gz" ;;
	macos) archive="odin-macos-arm64-$ODIN_TAG.tar.gz" ;;
	windows) archive="odin-windows-amd64-$ODIN_TAG.zip" ;;
	esac
	if [ ! -d "$DEPS/odin" ]; then
		download "$ODIN_URL" "$archive"
		unpack "$archive" "$DEPS/odin" yes
	fi
	"$DEPS/odin/odin" version
}

fetch_wgpu() {
	local name="$1" target
	target="$DEPS/odin/vendor/wgpu/lib/$name"
	if ! compgen -G "$target/lib/*wgpu_native.*" >/dev/null; then
		download "$WGPU_URL" "$name.zip"
		unpack "$name.zip" "$target" no
	fi
}

build_sdl() {
	local name="$1" target="$DEPS/sdl-$1"
	shift
	if [ -f "$target/link.txt" ]; then
		return
	fi
	download "$SDL_URL" "SDL3-$SDL_TAG.tar.gz"
	if [ ! -d "$DEPS/sdl-source" ]; then
		unpack "SDL3-$SDL_TAG.tar.gz" "$DEPS/sdl-source" yes
	fi
	local work="$DEPS/sdl-work-$name" generator=()
	if command -v ninja >/dev/null; then
		generator=(-G Ninja)
	fi
	rm -rf "$work" "$target"
	cmake -S "$DEPS/sdl-source" -B "$work" ${generator[@]+"${generator[@]}"} \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$target" -DCMAKE_INSTALL_LIBDIR=lib \
		-DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
		-DSDL_CAMERA=OFF -DSDL_GPU=OFF -DSDL_RENDER=OFF -DSDL_HAPTIC=OFF -DSDL_HIDAPI=OFF \
		-DSDL_JOYSTICK=OFF -DSDL_SENSOR=OFF -DSDL_POWER=OFF -DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF "$@"
	cmake --build "$work" --parallel
	cmake --install "$work" >/dev/null
	sed -n 's/^Libs\(\.private\)\{0,1\}: *//p' "$target/lib/pkgconfig/sdl3.pc" |
		tr ' ' '\n' | sed -e '/^-L/d' -e '/^-lSDL3$/d' -e '/^$/d' | tr '\n' ' ' >"$target/link.txt"
	rm -rf "$work"
	echo "SDL for $name links with: $(cat "$target/link.txt")"
}

fetch_sdl_windows() {
	if [ ! -f "$DEPS/sdl-windows/ready" ]; then
		download "$SDL_URL" "SDL3-devel-$SDL_TAG-VC.zip"
		unpack "SDL3-devel-$SDL_TAG-VC.zip" "$DEPS/sdl-windows" yes
		cp "$DEPS/sdl-windows/lib/x64/SDL3.lib" "$DEPS/sdl-windows/lib/x64/SDL3.dll" "$DEPS/odin/vendor/sdl3/"
		touch "$DEPS/sdl-windows/ready"
	fi
}

fetch_host() {
	case "$HOST" in
	linux)
		fetch_wgpu wgpu-linux-x86_64-release
		build_sdl linux
		;;
	macos)
		fetch_wgpu wgpu-macos-aarch64-release
		build_sdl macos -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0
		;;
	windows)
		fetch_wgpu wgpu-windows-x86_64-msvc-release
		fetch_sdl_windows
		;;
	esac
}

fetch_ios() {
	local flags=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0)
	fetch_wgpu wgpu-macos-aarch64-release
	for platform in "$@"; do
		case "$platform" in
		simulator)
			fetch_wgpu wgpu-ios-aarch64-simulator-release
			build_sdl ios-simulator "${flags[@]}" -DCMAKE_OSX_SYSROOT=iphonesimulator
			;;
		device)
			fetch_wgpu wgpu-ios-aarch64-release
			build_sdl ios-device "${flags[@]}" -DCMAKE_OSX_SYSROOT=iphoneos
			;;
		esac
	done
}

mkdir -p "$DEPS"
fetch_odin
for part in "${@:-host}"; do
	case "$part" in
	host) fetch_host ;;
	compiler) ;;
	ios) fetch_ios simulator device ;;
	ios-simulator) fetch_ios simulator ;;
	ios-device) fetch_ios device ;;
	*)
		echo "usage: fetch_deps.sh [host] [compiler] [ios] [ios-simulator] [ios-device]" >&2
		exit 2
		;;
	esac
done
rm -rf "$DEPS/archives" "$DEPS/sdl-source"
