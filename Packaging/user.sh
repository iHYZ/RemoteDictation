#!/bin/bash
# Runs as the GUI user, never as root. All home-directory operations stay here.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
fail() { echo "$*" >&2; exit 1; }
[[ $EUID -ge 501 && "$HOME" == /* && -d "$HOME" ]] || fail '需要登录用户的主目录。'
cd "$HOME"
bundle="遥控听写.app"
folder="$HOME/Applications"
agentDir="$HOME/Library/LaunchAgents"
app="$folder/$bundle"
id=local.a1513.dictation
agent="$agentDir/$id.login.plist"
action=$1
stage=$2
nonce="${stage##*/}"
[[ "$nonce" =~ ^rdpkg\.[A-Za-z0-9]+$ ]] || fail '安装临时目录无效。'
temp="$folder/.$nonce"
check_existing() {
    [[ ! -L "$app" && ! -L "$agent" ]] || fail '应用或登录项为符号链接，已停止。'
    if [[ -e "$app" ]]; then
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == "$id" ]] || fail '存在其他同名应用。'
    fi
    if [[ -e "$agent" ]]; then
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$agent")" == "$id.login" ]] || fail '登录项冲突。'
    fi
    if pgrep -U "$EUID" -x RemoteDictation >/dev/null; then
        fail '请先从菜单栏退出「遥控听写」。'
    fi
}
restore_previous() {
    [[ -d "$temp" && ! -L "$temp" ]] || return 0
    if [[ -e "$temp/publish" && ! -e "$temp/new.app" && -e "$app" ]]; then
        mv "$app" "$temp/new.app" || return 1
    fi
    if [[ -e "$temp/previous.app" ]]; then
        [[ ! -e "$app" ]] || return 1
        mv "$temp/previous.app" "$app" || return 1
    fi
    if [[ -f "$temp/new-agent" ]]; then rm -f "$agent"; fi
    rm -rf "$temp"
}
case "$action" in
    check) check_existing ;;
    prepare)
        check_existing
        mkdir -p "$folder" "$agentDir"
        mkdir -m 700 "$temp"
        trap 'restore_previous || echo "请保留旧版备份 $temp" >&2' EXIT
        ditto "$stage/$bundle" "$temp/new.app"
        codesign --verify --strict --deep -R="identifier \"$id\" and cdhash H\"$3\"" "$temp/new.app"
        if [[ -e "$app" ]]; then
            mv "$app" "$temp/previous.app"
        elif [[ ! -e "$agent" ]]; then
            touch "$temp/new-agent"
            plutil -create xml1 "$temp/login.plist"
            plutil -insert Label -string "$id.login" "$temp/login.plist"
            plutil -insert ProgramArguments -array "$temp/login.plist"
            plutil -insert ProgramArguments.0 -string /usr/bin/open "$temp/login.plist"
            plutil -insert ProgramArguments.1 -string -g "$temp/login.plist"
            plutil -insert ProgramArguments.2 -string "$app" "$temp/login.plist"
            plutil -insert RunAtLoad -bool true "$temp/login.plist"
            plutil -insert LimitLoadToSessionType -string Aqua "$temp/login.plist"
            mv "$temp/login.plist" "$agent"
        fi
        touch "$temp/publish"
        mv "$temp/new.app" "$app"
        trap - EXIT
        ;;
    rollback) restore_previous ;;
    finish)
        rm -rf "$temp"
        /usr/bin/open -g "$app" || echo '请从 ~/Applications 手动启动遥控听写。' >&2
        ;;
    remove)
        check_existing
        launchctl bootout "gui/$EUID/$id.login" 2>/dev/null || true
        rm -f "$agent"
        rm -rf "$app"
        defaults delete "$id" 2>/dev/null || true
        ;;
    *) fail '未知安装操作。' ;;
esac
