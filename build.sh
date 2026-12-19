#!/bin/bash
# Only creates files in build/. No administrator rights, downloads or app launch.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v brew >/dev/null; then
    echo '请先安装 Homebrew（https://brew.sh/）。' >&2
    exit 1
fi
prefix="$(brew --prefix)"
speex="$prefix/opt/speex"
portaudio="$prefix/opt/portaudio"
if [[ ! -f "$speex/lib/libspeex.a" || ! -f "$portaudio/lib/libportaudio.a" ]]; then
    echo '请先执行 brew install speex portaudio' >&2
    exit 1
fi

mkdir -p build
stage="$(mktemp -d build/compile.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/遥控听写.app"
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources" "$stage/AppIcon.iconset"
cc=(/usr/bin/xcrun clang -O2 -Wall)
"${cc[@]}" -fobjc-arc Sources/Capture/Trace.m -framework Foundation -framework Security -lutil -o "$stage/Trace"
"${cc[@]}" -I"$speex/include" -I"$portaudio/include" -c Sources/App/Remote.c -o "$stage/Remote.o"
"${cc[@]}" -fobjc-arc Sources/App/App.m "$stage/Remote.o" \
    "$speex/lib/libspeex.a" "$portaudio/lib/libportaudio.a" \
    -framework IOKit -framework Cocoa -framework CoreAudio -framework AudioToolbox \
    -framework AudioUnit -framework ApplicationServices -o "$contents/MacOS/RemoteDictation"
"${cc[@]}" -fobjc-arc scripts/Icon.m -framework Cocoa -o "$stage/Icon"
"$stage/Icon" "$stage/AppIcon.iconset"
/usr/bin/iconutil -c icns "$stage/AppIcon.iconset" -o "$resources/AppIcon.icns"
cp Resources/Info.plist "$contents/"
/usr/bin/plutil -replace LSMinimumSystemVersion -string "$(/usr/bin/sw_vers -productVersion | cut -d. -f1).0" "$contents/Info.plist"
/usr/bin/plutil -insert HomebrewPrefix -string "$prefix" "$contents/Info.plist"
cp Resources/使用说明.txt "$resources/"
cp LICENSE "$resources/"
cp -R LICENSES "$resources/"
/usr/bin/codesign --force --sign - --identifier local.a1513.dictation.trace "$stage/Trace"
/usr/bin/codesign --force --sign - --identifier local.a1513.dictation "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/codesign --verify --strict "$stage/Trace"
if [[ -e build/遥控听写.app ]]; then mv build/遥控听写.app "$stage/old.app"; fi
mv "$app" build/
mv -f "$stage/Trace" build/Trace
echo '构建完成  build/遥控听写.app  ·  build/Trace'
