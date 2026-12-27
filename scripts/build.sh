#!/bin/bash
# Builds build/TypingFixer.app (universal, ad-hoc signed) and build/TypingFixer-<version>.dmg.
# Fails if the binary links or references any networking API.
set -euo pipefail
VERSION="${1:-0.0.0-dev}"
cd "$(dirname "$0")/.."

rm -rf build
mkdir -p build
for arch in arm64 x86_64; do
  swift build -c release --triple "$arch-apple-macosx13.0"
  # Newer toolchains share one output dir across arches: copy each binary out before the next build.
  cp "$(swift build -c release --triple "$arch-apple-macosx13.0" --show-bin-path)/TypingFixer" "build/TypingFixer-$arch"
done

APP=build/TypingFixer.app
BIN=$APP/Contents/MacOS/TypingFixer
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
lipo -create -output "$BIN" build/TypingFixer-{arm64,x86_64} && rm build/TypingFixer-{arm64,x86_64}
sed "s/__VERSION__/$VERSION/" Resources/Info.plist > "$APP/Contents/Info.plist"

"$BIN" --selftest

# No-network guarantee: no networking frameworks, socket/DNS/URL-loading symbols, or URLs.
if otool -L "$BIN" | grep -E 'Network\.framework|CFNetwork'; then echo "::error::links a networking framework"; exit 1; fi
if nm -u "$BIN" | grep -E '_(socket|connect|getaddrinfo|gethostbyname|nw_[a-z_]+|CFSocket[A-Za-z]*|CFStream[A-Za-z]*|CFHTTP[A-Za-z]*)$|URLSession|NSURLConnection|NSURLRequest'; then
  echo "::error::references a networking symbol"; exit 1
fi
if strings -a "$BIN" | grep -E 'https?://'; then echo "::error::contains a URL"; exit 1; fi
echo "no-network check ok"

# SIGN_ID: SHA-1 of the stable signing cert (set in release.yml), so Accessibility survives upgrades.
codesign --force --sign "${SIGN_ID:--}" --options runtime "$APP"

mkdir build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname TypingFixer -srcfolder build/dmg -ov -format UDZO "build/TypingFixer-$VERSION.dmg"
rm -rf build/dmg
