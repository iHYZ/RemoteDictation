#!/bin/bash
# Run in a clean checkout on Apple Silicon. Only the release builder needs development tools.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=26.0
export COPYFILE_DISABLE=1
[[ "$(uname -m)" == arm64 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]]
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
mkdir -p dist build
stage="$(mktemp -d build/release.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
whisper=build/whisper-upstream
pin=f049fff95a089aa9969deb009cdd4892b3e74916
if [[ ! -d "$whisper/.git" ]]; then
    git clone --depth 1 --branch v1.9.1 https://github.com/ggml-org/whisper.cpp.git "$whisper"
fi
[[ "$(git -C "$whisper" rev-parse HEAD)" == "$pin" && -z "$(git -C "$whisper" status --porcelain)" ]] || {
    echo 'Unexpected whisper.cpp source tree' >&2
    exit 1
}
model="$HOME/.cache/whisper/ggml-small.bin"
if [[ ! -f "$model" ]]; then /usr/bin/python3 -I scripts/manage.py model; fi
[[ "$(shasum -a 256 "$model" | cut -d' ' -f1)" == 1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b ]]
cmake -S "$whisper" -B build/whisper-static -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    "-DCMAKE_C_FLAGS=-ffile-prefix-map=$PWD=." "-DCMAKE_CXX_FLAGS=-ffile-prefix-map=$PWD=." \
    -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_BACKEND_DL=OFF -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_SERVER=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_CURL=OFF -DGGML_CCACHE=OFF
cmake --build build/whisper-static --target whisper-cli --parallel 6
/bin/bash build.sh
/usr/bin/python3 -I Tests/verify.py

for mode in install uninstall; do
    root="$stage/$mode"
    scripts="$root/scripts"
    res="$root/resources"
    mkdir -p "$scripts" "$res"
    cp Packaging/postinstall Packaging/user.sh scripts/service.sh "$scripts/"
    echo "$mode" > "$scripts/operation"
    if [[ "$mode" == install ]]; then
        title="遥控听写 $version"
        name="RemoteDictation-$version-arm64.pkg"
        cp Packaging/{welcome,done}.html "$res/"
        cp build/Trace "$scripts/"
        app="$scripts/RemoteDictation.app"
        ditto --noextattr --noacl build/遥控听写.app "$app"
        info="$app/Contents/Info.plist"
        plutil -remove HomebrewPrefix "$info"
        plutil -replace LSMinimumSystemVersion -string 26.0 "$info"
        plutil -insert BundledWhisper -bool true "$info"
        resources="$app/Contents/Resources"
        cli="$app/Contents/MacOS/whisper-cli"
        install -m 755 build/whisper-static/bin/whisper-cli "$cli"
        install -m 644 "$model" "$resources/ggml-small.bin"
        cp "$whisper/LICENSE" "$resources/LICENSES/whisper.cpp.txt"
        sed -n '/^Copyright 2025 David Reid$/,/^SOFTWARE\.$/p' "$whisper/examples/miniaudio.h" > "$resources/LICENSES/miniaudio.txt"
        sed -n '/^Copyright (c) 2017 Sean Barrett$/,/^SOFTWARE\.$/p' "$whisper/examples/stb_vorbis.c" > "$resources/LICENSES/stb_vorbis.txt"
        codesign --force --sign - --identifier local.a1513.whisper-cli "$cli"
        codesign --force --sign - --identifier local.a1513.dictation "$app"
        codesign --verify --strict --deep "$app"
        size="$(du -sk "$app" | cut -f1)"
    else
        title="卸载遥控听写 $version"
        name="RemoteDictation-Uninstall-$version.pkg"
        echo '<html><meta charset="utf-8"><h2>卸载遥控听写</h2><p>请先从菜单栏退出「遥控听写」。继续将移除应用和内置模型、偏好、登录项、采集服务及其 PacketLogger 副本。保留原版 PacketLogger、状态日志和源码版共享的依赖及模型缓存。</p></html>' > "$res/welcome.html"
        echo '<html><meta charset="utf-8"><h2>已移除遥控听写及其后台服务。</h2></html>' > "$res/done.html"
        size=0
    fi
    id="local.a1513.dictation.$mode"
    sed -e "s/@ID@/$id/g" -e "s/@MODE@/$mode/g" -e "s/@TITLE@/$title/g" -e "s/@VERSION@/$version/g" -e "s/@SIZE@/$size/g" Packaging/distribution.xml > "$root/Distribution"
    pkgbuild --nopayload --identifier "$id" --version "$version" --scripts "$scripts" "$root/Component.pkg"
    productbuild --distribution "$root/Distribution" --resources "$res" --package-path "$root" "$stage/$name"
done
/usr/bin/python3 -I Tests/verify_release.py "$stage"
mv "$stage/RemoteDictation-$version-arm64.pkg" "$stage/RemoteDictation-Uninstall-$version.pkg" dist/
(cd dist && shasum -a 256 "RemoteDictation-$version-arm64.pkg" "RemoteDictation-Uninstall-$version.pkg" > SHA256SUMS.txt)
cat dist/SHA256SUMS.txt
