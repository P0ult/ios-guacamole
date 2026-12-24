#!/bin/bash
# Builds the parts that run inside iOS (Wi-Fi, Bluetooth, audio, OpenGL ES, Metal) on your own Mac.
#   bash mac-build-all.sh        -> ~/ios-guacamole-build/guacamole-parts.zip
# Needs Xcode (opened once) and Homebrew. Installs a few Homebrew packages and a Rust toolchain, without upgrading
# what is already there; everything else stays in ~/ios-guacamole-build and can be deleted afterwards. No sudo.
set -euo pipefail
W=$HOME/ios-guacamole-build; mkdir -p "$W/logs"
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
brew install bison flex glslang llvm ninja rustup
export PATH="$P/opt/rustup/bin:$PATH" METAL_WORK=$W/metal-work
rustup toolchain install 1.98.0 --profile minimal; rustup target add aarch64-apple-ios --toolchain 1.98.0
R=$W/src
if [ -d "$R/.git" ]; then git -C "$R" fetch -q --depth 1 origin ios16 && git -C "$R" reset -q --hard FETCH_HEAD
else git clone -q --depth 1 -b ios16 https://github.com/P0ult/ios-guacamole "$R"; fi
cd "$R"; mkdir -p "$METAL_WORK"
# the scripts expect an Apple chip Mac's Homebrew folder
[ "$P" = /opt/homebrew ] || sed -i '' "s#/opt/homebrew#$P#g" userland/mesa/mk-mesa.sh tools/build-turnip-ios.sh tools/build-m2v-bridge.sh
run() {
	local n=$1; shift; echo "$(date +%T) building $n ..."
	"$@" > "$W/logs/$n.log" 2>&1 && { echo "$(date +%T) $n done"; return 0; }
	echo "=== $n FAILED, end of its logs:"; tail -30 "$W/logs/$n.log"
	case $n in
	mesa) tail -30 userland/mesa/build/meson-setup.log userland/mesa/build/ninja.log 2>/dev/null ;;
	turnip) tail -30 "$METAL_WORK"/turnip/*.log 2>/dev/null ;;
	esac; return 1
}
run bridge sh tools/build-m2v-bridge.sh & b=$!
run turnip sh tools/build-turnip-ios.sh & t=$!
bad=0; wait $b || bad=1; wait $t || bad=1
[ $bad = 1 ] || run metal2 sh userland/metal2/build.sh || bad=1
{ run mesa bash userland/mesa/mk-mesa.sh && run helpers sh userland/build.sh; } || bad=1
run audio sh userland/audio/build.sh || bad=1
[ $bad = 0 ] || { echo; echo "NOT FINISHED: copy everything above, from the first FAILED line, and send it to Claude."; exit 1; }
[ -f userland/out/libsweet-gl.dylib ] && [ -f userland/out/wland ] && [ -f userland/out/btbridge ] || { echo "NOT FINISHED: a file is missing"; ls userland/out; exit 1; }
rm -rf "$W/parts"; mkdir -p "$W/parts/userland" "$W/parts/metal2" "$W/parts/audio"
cp -R userland/out/. "$W/parts/userland/"; mv "$W/parts/userland/HakiosAudio.driver" "$W/parts/audio/"; cp -R userland/metal2/out/. "$W/parts/metal2/"
(cd "$W/parts" && find . -type f ! -name SHA256SUMS -exec shasum -a 256 {} + > SHA256SUMS && rm -f ../guacamole-parts.zip && zip -qry ../guacamole-parts.zip .)
echo; echo "ALL DONE: $W/guacamole-parts.zip"; shasum -a 256 "$W/guacamole-parts.zip"; open -R "$W/guacamole-parts.zip" || true
