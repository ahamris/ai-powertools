#!/bin/bash
# ./build.sh            build, test and install AI PowerTools on this Mac
# ./build.sh installer  create dist/AI-PowerTools-<version>.dmg (Apple Silicon and Intel, macOS 14+)
# SIGN_ID="Developer ID Application: …" signs with your own certificate; without it the app is signed ad hoc.
set -eo pipefail
cd "$(dirname "$0")"
SRC=(); for f in Sources/*.swift; do SRC+=("$f"); done
VERSION=$(plutil -extract CFBundleShortVersionString raw Info.plist)
BIN=powertools-assistant
python3 translations.py check
plutil -lint -s Info.plist ./*.lproj/*.strings
mkdir -p build
for a in arm64 x86_64; do xcrun swiftc -O -swift-version 5 -target $a-apple-macosx14.0 "${SRC[@]}" -o build/AIPowerTools-$a & P+=($!); done
(cd engine && export MACOSX_DEPLOYMENT_TARGET=14.0 RUSTFLAGS="--remap-path-prefix=$HOME=~" && cargo test -q --release --target aarch64-apple-darwin && cargo build -q --release --target aarch64-apple-darwin --target x86_64-apple-darwin) & P+=($!)
for p in "${P[@]}"; do wait "$p"; done
lipo -create build/AIPowerTools-{arm64,x86_64} -output build/AIPowerTools
lipo -create engine/target/{aarch64,x86_64}-apple-darwin/release/$BIN -output build/$BIN
perl -0777 -pi -e 's{\Q$ENV{HOME}\E}{"~" . "/" x (length($ENV{HOME}) - 1)}ge' build/$BIN 2>/dev/null   # no home folder name in the shipped file
codesign --force --sign - build/$BIN 2>/dev/null   # that edit breaks the signature; macOS stops a program with a broken one

sign() { if [ -n "${SIGN_ID:-}" ]; then codesign --force --options runtime --timestamp --entitlements entitlements.plist --sign "$SIGN_ID" "$1"; else codesign --force --sign - "$1"; fi; }
bundle() {   # $1 = target app
  rm -rf "$1/Contents/Resources"; mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
  cp Info.plist "$1/Contents/Info.plist"; cp build/AIPowerTools "$1/Contents/MacOS/AIPowerTools"
  cp -R AppIcon.icns en.lproj nl.lproj examples build/$BIN "$1/Contents/Resources/"
  sign "$1/Contents/Resources/$BIN"; sign "$1"
}

if [ "${1:-}" = installer ]; then
  T=$(mktemp -d); mkdir -p dist
  bundle "$T/AI PowerTools.app"; ln -s /Applications "$T/Applications"; cp "Read me.txt" "$T/"
  hdiutil create -quiet -ov -volname "AI PowerTools" -srcfolder "$T" -format UDZO "dist/AI-PowerTools-$VERSION.dmg"
  echo "Done: $PWD/dist/AI-PowerTools-$VERSION.dmg"
else
  AIPT_SETTINGS=$(mktemp -d)/settings.json build/AIPowerTools --self-test
  [ "${1:-}" = test ] && exit
  pkill -f '/Applications/AI PowerTools.app/Contents/MacOS/AIPowerTools' || true
  bundle "/Applications/AI PowerTools.app"
  open "/Applications/AI PowerTools.app"
fi
