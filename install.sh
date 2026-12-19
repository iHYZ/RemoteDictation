#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
die() { echo "$*" >&2; exit 1; }
case "${1:-install}" in
    -h|--help)
        echo "用法  ./install.sh [install | --check | --prepare | uninstall]"
        echo "  install     一键安装或更新，默认操作"
        echo "  --check     只检查环境，不安装、不下载、不修改系统"
        echo "  --prepare   安装缺少的构建依赖、下载模型、构建和自测，不部署"
        echo "  uninstall   卸载应用与服务，保留模型和第三方工具"
        exit 0 ;;
    install|--check|--prepare|uninstall) mode="${1:-install}" ;;
    *) die '参数不正确，请运行 ./install.sh --help' ;;
esac
[[ $# -le 1 ]] || die '请只传一个选项。'
[[ "$(uname -s)" == Darwin ]] || die '遥控听写需要 macOS。'
[[ $EUID -ne 0 ]] || die '请使用当前登录账户运行，不要加 sudo。'
if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! /usr/bin/xcrun --find clang >/dev/null 2>&1; then
    die '请先运行 xcode-select --install，完成后重新打开安装程序。'
fi
manage=(/usr/bin/python3 -I scripts/manage.py)
if [[ $mode == uninstall ]]; then
    exec "${manage[@]}" uninstall
fi
[[ "$(/usr/bin/uname -m)" == arm64 ]] || die '此安装器面向 Apple Silicon，请使用原生终端。'
[[ "$(/usr/bin/sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || die '需要 macOS 14 或更新版本，推荐已验证的 macOS 26。'
command -v brew >/dev/null || die '请先安装 Homebrew（https://brew.sh/），再重新打开安装程序。'
prefix="$(brew --prefix)"
echo "环境  macOS $(sw_vers -productVersion) · arm64 · Homebrew $prefix"
missing=()
[[ -f "$prefix/opt/speex/lib/libspeex.a" ]] || missing+=(speex)
[[ -f "$prefix/opt/portaudio/lib/libportaudio.a" ]] || missing+=(portaudio)
[[ -x "$prefix/bin/whisper-cli" || -x "$prefix/opt/whisper.cpp/bin/whisper-cli" ]] || missing+=(whisper.cpp)
if [[ $mode == --check ]]; then
    failed=0
    if (( ${#missing[@]} )); then
        echo "待安装  ${missing[*]}"
        failed=1
    fi
    "${manage[@]}" check || failed=1
    exit "$failed"
fi

echo '1/4  检查本机 Apple PacketLogger'
"${manage[@]}" packetlogger
echo '2/4  准备音频库、Whisper 和本机模型'
if (( ${#missing[@]} )); then brew install "${missing[@]}"; fi
"${manage[@]}" model
echo '3/4  构建应用并测试音频解析'
/bin/bash build.sh
/usr/bin/python3 -I Tests/verify.py
if [[ $mode == --prepare ]]; then
    echo '准备完成，未部署或重启任何服务。'
    exit 0
fi
echo '4/4  安装应用和专用蓝牙采集服务'
echo '使用中会临时开启系统蓝牙调试。暂停、断开或退出后恢复。'
exec "${manage[@]}" install
