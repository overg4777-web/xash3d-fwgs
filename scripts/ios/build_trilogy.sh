#!/bin/bash
# Builds an unsigned iOS IPA holding the engine plus the server and client
# libraries for Half-Life (valve), Opposing Force (gearbox) and Blue Shift
# (bshift). Game data is never bundled: the app reads it from Documents.
#
# Env:
#   HLSDK_REPO   git URL of hlsdk-portable (default FWGS upstream)
#   HLSDK_GAMES  space separated branch:gamedir pairs
#   HLSDK_OPTIONAL_GAMES  the same, built from HLSDK_OPTIONAL_REPO and left
#                out if they fail ("" for none); default: the fork's ios-ag
#                branch (Adrenaline Gamer and our multiplayer modes) as "ag",
#                and ios-coop's co-op server library "hlcoop" in valve
#   IPA_NAME     output file name in artifacts/

set -e

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

HLSDK_REPO=${HLSDK_REPO:-https://github.com/FWGS/hlsdk-portable}
HLSDK_GAMES=${HLSDK_GAMES:-"master:valve opfor:gearbox bshift:bshift"}
# optional extra game libraries: a failure leaves them out of the IPA
# instead of failing the build (empty: none)
# (from the fork, where our multiplayer modes live)
HLSDK_OPTIONAL_REPO=${HLSDK_OPTIONAL_REPO:-https://github.com/sithewok13-dev/hlsdk-portable}
# branch:gamedir, or branch:gamedir:lib for a server library of its own
# in an existing game folder (its client is that game's, not rebuilt)
HLSDK_OPTIONAL_GAMES=${HLSDK_OPTIONAL_GAMES-"ios-ag:ag ios-coop:valve:hlcoop"}
IPA_NAME=${IPA_NAME:-Xash3D-iOS-unsigned.ipa}

# phone-sized menus (bigger close button and text), ours and CS's
. scripts/ios/patch_mainui.sh
patch_menu_buttons 3rdparty/mainui
patch_menu_text 3rdparty/mainui
# the cheat's ammo, in each game's code
. scripts/ios/patch_hlsdk.sh

mkdir -p build
./waf configure --enable-lto --ios build install --destdir=build/ios 2>&1 | tee build/waf.log
if [ "${PIPESTATUS[0]}" -ne 0 ]; then
	# compiler errors first, then the end of the log (configure failures show there)
	grep -E "error:|Error" build/waf.log | head -60 || true
	tail -40 build/waf.log
	exit 1
fi

if [ ! -d build/SDL2.framework ]; then
	cp -R /Library/Frameworks/SDL2.framework build/
fi

LIBSDIR="$ROOT/build/ios/libs"
mkdir -p "$LIBSDIR"

# builds one hlsdk branch's libraries for one game folder
build_hlsdk() {
	branch=$1
	gamedir=$2
	prefix=$3
	repo=$4
	lib=$5
	src="$ROOT/build/hlsdk-$branch"
	extra=""
	[ -n "$lib" ] && extra="-DSERVER_LIBRARY_NAME=$lib -DBUILD_CLIENT=OFF"

	rm -rf "$src"
	git clone --recursive --depth 1 -b "$branch" "$repo" "$src" || return 1
	git -C "$src" log -1 --format='hlsdk %h %s'
	patch_hlsdk_ammo "$src" || return 1

	# Release builds of hlsdk are broken on iOS upstream, so build Debug,
	# like scripts/gha/build_ios.sh does. Asserts are off: iOS keeps a game
	# library loaded after a game switch, and PM_Init asserts on a second init.
	cmake -S "$src" -B "$src/build" \
		-DCMAKE_SYSTEM_NAME=iOS \
		-DCMAKE_OSX_ARCHITECTURES=arm64 \
		-DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 \
		-DCMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT=0 \
		-DCMAKE_INSTALL_PREFIX="$prefix" \
		-DGAMEDIR="$gamedir" \
		-DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_FLAGS_DEBUG="-g -DNDEBUG" -DCMAKE_CXX_FLAGS_DEBUG="-g -DNDEBUG" $extra || return 1
	cmake --build "$src/build" --target install -j"$(sysctl -n hw.ncpu)" || return 1
}

for pair in $HLSDK_GAMES; do
	echo "::group::hlsdk ${pair%%:*} -> ${pair##*:}"
	build_hlsdk "${pair%%:*}" "${pair##*:}" "$LIBSDIR" "$HLSDK_REPO"
	echo "::endgroup::"
done

# optional ones go to their own folder first, so a half-built one can't
# leave pieces in the IPA
for entry in $HLSDK_OPTIONAL_GAMES; do
	IFS=: read -r obranch odir olib <<< "$entry"
	echo "::group::hlsdk $obranch -> $odir ${olib:+($olib) }(optional)"
	staged="$ROOT/build/ios/optional-$obranch"
	rm -rf "$staged"
	if ( build_hlsdk "$obranch" "$odir" "$staged" "$HLSDK_OPTIONAL_REPO" "$olib" ); then
		cp -R "$staged"/. "$LIBSDIR"/
		echo "Optional game $odir ${olib:+($olib) }: built"
	else
		echo "::warning::Optional game $odir ${olib:+($olib) }(hlsdk $obranch) failed to build; left out of the IPA"
	fi
	echo "::endgroup::"
done

# Counter-Strike 1.6 (optional, as above): cs16-client's client, its own
# menus (fonts by stb_truetype, as on Android: no FreeType for iOS here) and
# ReGameDLL_CS server (with the game's own bots), in "cstrike", plus an
# extras.pk3 of cs16-client's own touch layouts, icons and settings. It has no
# iOS naming of its own, so its libraries are renamed to <name>_ios_arm64.dylib.
#
# cs16-client's own extras.pk3 is NOT shipped: besides those files it carries
# Valve's game files (Counter-Strike's training maps tr_1, tr_1a, tr_2, tr_3
# and sound/training, the bots' BotProfile.db, BotChatter.db and
# sound/radio/bot voices, Counter-Strike's menu art gfx/shell and the launcher
# sounds in media) and YaPB's files (YaPB isn't built here). Players copy
# those from their own games; the IPA must hold no game data, and
# scripts/ios/check_no_game_data.py fails the build if it does.
CS16_REPO=${CS16_REPO-https://github.com/Velaron/cs16-client}
build_cs16() {
	cssrc="$ROOT/build/cs16-client"
	staged=$1
	rm -rf "$cssrc" "$staged"
	git clone --recursive --depth 1 --shallow-submodules "$CS16_REPO" "$cssrc" || return 1
	git -C "$cssrc" log -1 --format='cs16-client %h %s'
	# The CS server opens the engine's filesystem_stdio itself, from the
	# current directory, which on iOS is Documents, not the app: without it
	# bot chatter loading reads a NULL filesystem (Training crashed). Also try
	# the app's own folder, where the engine loaded it from.
	csmod="$cssrc/3rdparty/ReGameDLL_CS/regamedll/public/interface.cpp"
	perl -0pi -e 's|(_snprintf\(str, sizeof\(str\), "%s\.dylib", szAbsoluteModuleName\);\r?\n\t\thDLL = dlopen\(str, RTLD_NOW\);\r?\n)|$1\t\tif (!hDLL)\n\t\t{\n\t\t\t_snprintf(str, sizeof(str), "\@executable_path/%s", pModuleName);\n\t\t\thDLL = dlopen(str, RTLD_NOW);\n\t\t}\n|' "$csmod"
	grep -q '@executable_path/%s' "$csmod" || { echo "cs16-client: filesystem path patch didn't apply"; return 1; }
	patch_menu_buttons "$cssrc/3rdparty/mainui_cpp" || return 1
	patch_menu_text "$cssrc/3rdparty/mainui_cpp" || return 1
	# Keep Multiplayer and Console in the main column even without New Game.
	git -C "$cssrc/3rdparty/mainui_cpp" apply < scripts/ios/cs_main_menu.patch || return 1
	cmake -S "$cssrc" -B "$cssrc/build" \
		-DCMAKE_SYSTEM_NAME=iOS \
		-DCMAKE_OSX_ARCHITECTURES=arm64 \
		-DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 \
		-DCMAKE_BUILD_TYPE=Release \
		-DBUILD_MAINUI=ON \
		-DMAINUI_USE_STB=ON \
		-DCMAKE_INSTALL_PREFIX="$staged" || return 1
	# just the client, the menus and the server (its bots included): not
	# YaPB, the separate bot add-on, nor the install step that would want it
	if ! cmake --build "$cssrc/build" --target client menu regamedll -j"$(sysctl -n hw.ncpu)" > "$cssrc/build.log" 2>&1; then
		echo "cs16-client errors:"
		grep -E "error|Error" "$cssrc/build.log" | grep -v "warning" | head -40
		return 1
	fi
	mkdir -p "$staged/cstrike/cl_dlls" "$staged/cstrike/dlls"
	find "$cssrc/build" -name 'client*.dylib' -exec cp {} "$staged/cstrike/cl_dlls/" \;
	find "$cssrc/build" -name 'menu*.dylib' -exec cp {} "$staged/cstrike/cl_dlls/" \;
	# only these parts of 3rdparty/cs16client-extras, never the rest
	python3 - "$cssrc/3rdparty/cs16client-extras" "$staged/cstrike/extras.pk3" <<'PY' || return 1
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
keep = ("touch/", "touch_default/", "touch_presets/", "userconfig.d/", "touch.cfg")
banned = (".bsp", ".wav", ".mp3", ".mdl", ".spr", ".wad", ".db", ".pak")
n = 0
with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
    for d, dirs, files in os.walk(src):
        dirs.sort()
        for f in sorted(files):
            path = os.path.join(d, f)
            name = os.path.relpath(path, src).replace(os.sep, "/")
            if name.startswith(keep) and not name.lower().endswith(banned):
                z.write(path, name)
                n += 1
print(f"cstrike/extras.pk3: {n} files of cs16-client's own")
sys.exit(0 if n else 1)
PY
	find "$cssrc/build" -name 'cs*.dylib' -path '*regamedll*' -exec cp {} "$staged/cstrike/dlls/" \;
	find "$staged" -name '*.dylib' | while read -r lib; do
		base=$(basename "$lib" .dylib)
		case "$base" in
			*_ios_arm64) ;;
			*_arm64) mv "$lib" "$(dirname "$lib")/${base%_arm64}_ios_arm64.dylib" ;;
			*) mv "$lib" "$(dirname "$lib")/${base}_ios_arm64.dylib" ;;
		esac
	done
	echo "cs16-client files (the libraries and extras.pk3 go in the IPA):"
	find "$staged" -type f | sort
	test -n "$(find "$staged" -name 'client_ios_arm64.dylib')" && test -n "$(find "$staged" -name 'cs_ios_arm64.dylib')" \
		&& test -n "$(find "$staged" -name 'menu_ios_arm64.dylib')"
}

if [ -n "$CS16_REPO" ]; then
	echo "::group::cs16-client -> cstrike (optional)"
	staged="$ROOT/build/ios/optional-cstrike"
	if ( build_cs16 "$staged" ); then
		mkdir -p "$LIBSDIR/cstrike"
		( cd "$staged" && find . \( -name '*.dylib' -o -name 'extras.pk3' \) -exec sh -c 'mkdir -p "$1/$(dirname "$2")" && cp "$2" "$1/$2"' _ "$LIBSDIR" {} \; )
		echo "Optional game cstrike: built"
	else
		echo "::warning::Optional game cstrike (cs16-client) failed to build; left out of the IPA"
	fi
	echo "::endgroup::"
fi

echo "Game libraries:"
find "$LIBSDIR" -name '*.dylib' | sort

./scripts/ios/createipa.sh

mkdir -p artifacts
mv build/xash3d.ipa "artifacts/$IPA_NAME"

# our iOS sources, compiled: shown at the end where the log is easy to read
echo "Compiled iOS sources:"
grep -oE "platform/ios/[a-z_]+\.(m|c)" build/waf.log | sort -u || true
echo "Warnings in iOS code:"
grep -E "platform/ios|input/input\.c" build/waf.log | grep -iE "warning|error" || echo "none"
