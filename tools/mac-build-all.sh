#!/bin/bash
# Builds the parts that run inside iOS (Wi-Fi, Bluetooth, audio, OpenGL ES, Metal) on your own Mac.
#   bash mac-build-all.sh        -> ~/ios-guacamole-build/guacamole-parts.zip
# Needs Xcode (opened once) and Homebrew. Installs a few Homebrew packages and a Rust toolchain, without upgrading
# what is already there; everything else stays in ~/ios-guacamole-build and can be deleted afterwards. No sudo.
# Safe to run again: finished work is reused. If a part fails, ~/ios-guacamole-build/send-to-claude.txt says why.
set -euo pipefail
W=$HOME/ios-guacamole-build; mkdir -p "$W/logs"; REPORT=$W/send-to-claude.txt; rm -f "$REPORT" "$W"/logs/*.failed
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then   # xcode-select may point at the command line tools
	for x in /Applications/Xcode*.app; do [ -d "$x/Contents/Developer" ] && export DEVELOPER_DIR="$x/Contents/Developer"; done
	xcrun --sdk iphoneos --show-sdk-path >/dev/null || { echo "Xcode is not ready: open it once, accept what it asks, then run this again."; exit 1; }
fi
xcodebuild -version | tr '\n' ' '; echo "iOS SDK $(xcrun --sdk iphoneos --show-sdk-version)"
BREW=$(command -v brew || ls /opt/homebrew/bin/brew /usr/local/bin/brew 2>/dev/null | head -1 || true)
[ -n "$BREW" ] || { echo "Homebrew is missing: install it from https://brew.sh, then run this again."; exit 1; }
[ "$(df -g "$HOME" | awk 'NR==2{print $4}')" -ge 15 ] || { echo "Less than 15 GB free on this Mac."; exit 1; }
eval "$("$BREW" shellenv)"; P=$("$BREW" --prefix)
export HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
brew install bison flex glslang llvm ninja rustup python@3.13
export PATH="$P/opt/rustup/bin:$P/opt/python@3.13/libexec/bin:$PATH" METAL_WORK=$W/metal-work
# Turnip needs Python 3.10 or newer; the one that comes with Xcode is 3.9
newpy() { "$1" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; }
newpy python3 || { echo "Python is still older than 3.10: $(command -v python3) $(python3 --version 2>&1)"; exit 1; }
echo "$(python3 --version) from $(command -v python3)"
rustup toolchain install 1.98.0 --profile minimal; rustup target add aarch64-apple-ios --toolchain 1.98.0
R=$W/src
if [ -d "$R/.git" ]; then git -C "$R" fetch -q --depth 1 origin ios16 && git -C "$R" reset -q --hard FETCH_HEAD
else git clone -q --depth 1 -b ios16 https://github.com/P0ult/ios-guacamole "$R"; fi
cd "$R"; mkdir -p "$METAL_WORK"; T=$METAL_WORK/turnip
if [ -d "$T/venv" ] && ! newpy "$T/venv/bin/python3"; then echo "replacing the old Python folder of the graphics driver"; rm -rf "$T/venv" "$T/build-ios"; fi
[ -f "$T/build-ios/build.ninja" ] || rm -rf "$T/build-ios"        # left over from a run that stopped early
# the scripts expect an Apple chip Mac's Homebrew folder
[ "$P" = /opt/homebrew ] || sed -i '' "s#/opt/homebrew#$P#g" userland/mesa/mk-mesa.sh tools/build-turnip-ios.sh tools/build-m2v-bridge.sh
run() {
	local n=$1; shift; echo "$(date +%T) building $n ..."
	"$@" > "$W/logs/$n.log" 2>&1 && { echo "$(date +%T) $n done"; return 0; }
	echo "$(date +%T) $n FAILED"; touch "$W/logs/$n.failed"; return 1
}
excerpt() { # FILE: the error lines, then the end
	[ -f "$1" ] || return 0
	echo "--- $1"; grep -n -E "error:|ERROR|FAILED|fatal|Traceback|not found" "$1" | tail -40 || true; echo "..."; tail -60 "$1"
}
report() {
	{
		echo "Report of mac-build-all.sh, $(date)"; xcodebuild -version | tr '\n' ' '; echo; python3 --version; sw_vers 2>/dev/null || true
		for n in bridge turnip metal2 mesa helpers audio; do
			if [ -f "$W/logs/$n.failed" ]; then echo "$n: FAILED"; elif [ -f "$W/logs/$n.log" ]; then echo "$n: ok"; else echo "$n: not run"; fi
		done
		for f in "$W"/logs/*.failed; do
			[ -f "$f" ] || continue
			n=$(basename "$f" .failed); echo; echo "################ $n"; excerpt "$W/logs/$n.log"
			case $n in
			mesa) for l in userland/mesa/build/meson-setup.log userland/mesa/build/ninja.log userland/mesa/build/build-*/meson-logs/meson-log.txt; do excerpt "$l"; done ;;
			turnip) for l in "$T"/*.log "$T"/build-ios/meson-logs/meson-log.txt; do excerpt "$l"; done ;;
			esac
		done
	} > "$REPORT" 2>&1 || true
	echo; echo "NOT FINISHED: send this file to Claude: $REPORT"; open -R "$REPORT" || true; exit 1
}
rm -f "$W"/logs/*.log
run bridge sh tools/build-m2v-bridge.sh & b=$!
run turnip sh tools/build-turnip-ios.sh & t=$!
bad=0; wait $b || bad=1; wait $t || bad=1
[ $bad = 1 ] || run metal2 sh userland/metal2/build.sh || bad=1
{ run mesa bash userland/mesa/mk-mesa.sh && run helpers sh userland/build.sh; } || bad=1
run audio sh userland/audio/build.sh || bad=1
[ $bad = 0 ] || report
for f in libsweet-gl.dylib libOSMesa.8.dylib wland btbridge mgtool HakiosAudio.driver/HakiosAudio; do
	[ -f "userland/out/$f" ] || { echo "userland/out/$f is missing" >> "$W/logs/helpers.log"; touch "$W/logs/helpers.failed"; bad=1; }
done
[ $bad = 0 ] || report
rm -rf "$W/parts"; mkdir -p "$W/parts/userland" "$W/parts/metal2" "$W/parts/audio"
cp -R userland/out/. "$W/parts/userland/"; mv "$W/parts/userland/HakiosAudio.driver" "$W/parts/audio/"; cp -R userland/metal2/out/. "$W/parts/metal2/"
(cd "$W/parts" && find . -type f ! -name SHA256SUMS -exec shasum -a 256 {} + > SHA256SUMS && rm -f ../guacamole-parts.zip && zip -qry ../guacamole-parts.zip .)
echo; echo "ALL DONE: $W/guacamole-parts.zip"; shasum -a 256 "$W/guacamole-parts.zip"; open -R "$W/guacamole-parts.zip" || true
