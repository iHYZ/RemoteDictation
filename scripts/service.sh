# Embedded by manage.py into a single macOS administrator authorization.
# Arguments: operation, console uid, private staging directory, helper SHA256, app CDHash.
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022
label=local.a1513.dictation.trace
dest=/Library/PrivilegedHelperTools/local.a1513.dictation
plist="/Library/LaunchDaemons/$label.plist"
operation=$1
account=$2
fail() { echo "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail '需要系统安装授权。'
[ "$(stat -f %u /dev/console)" = "$account" ] || fail '请从当前登录的桌面运行。'
[ ! -L "$dest" ] && [ ! -L "$plist" ] || fail '安装路径异常，已停止。'
if [ -e "$dest" ]; then
    [ "$(stat -f '%u:%Lp' "$dest")" = "0:755" ] || fail '采集服务目录所有者或权限不匹配。'
    [ -f "$dest/Trace" ] && [ -f "$plist" ] || fail '检测到不完整的旧安装，请先核对服务文件。'
    old_uid=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$plist")
    [ "$old_uid" = "$account" ] || fail '采集服务属于另一用户，请由原账户卸载。'
elif [ -e "$plist" ]; then
    fail '检测到同名服务，已停止。'
fi
stop_service() {
    # Never remove the only restore record while an active capture is winding down.
    for tick in 1 2 3 4 5 6 7 8; do
        [ ! -e "$dest/restore.plist" ] && break
        sleep 1
    done
    [ ! -e "$dest/restore.plist" ] || fail '蓝牙配置尚未恢复，已保留原服务和备份。'
    if launchctl print "system/$label" >/dev/null 2>&1; then
        launchctl bootout "system/$label" || fail '无法停止采集服务。'
    fi
    [ ! -e "$dest/restore.plist" ] || fail '恢复尚未完成，保留备份。'
}
if [ "$operation" = uninstall ]; then
    if [ -d "$dest" ]; then
        stop_service
        rm -f "$plist" "$dest/Trace"
        rm -rf "$dest/PacketLogger.app"
        rmdir "$dest" 2>/dev/null || echo '已保留目录内的其他文件。'
    fi
    exit 0
fi
[ "$operation" = install ] || fail '未知操作。'
stage=$3
digest=$4
hash=$5
[ -d /Library/PrivilegedHelperTools ] || install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
temp=$(mktemp -d /Library/PrivilegedHelperTools/.remote-dictation.XXXXXX)
changing=0
cleanup() {
    result=$?
    trap - EXIT INT TERM HUP
    set +e
    if [ "$changing" = 1 ]; then
        launchctl bootout "system/$label" 2>/dev/null
        if [ -e "$dest/restore.plist" ]; then
            echo "蓝牙恢复记录尚在，已保留安装备份 $temp" >&2
            exit 1
        fi
        if [ -d "$temp/previous" ]; then
            if [ -e "$dest" ]; then mv "$dest" "$temp/failed" || exit 1; fi
            mv "$temp/previous" "$dest" || exit 1
        elif [ "$fresh" = 1 ] && [ -d "$dest" ]; then
            mv "$dest" "$temp/failed" || exit 1
        fi
        if [ -f "$temp/old.plist" ]; then
            install -o root -g wheel -m 644 "$temp/old.plist" "$plist" || exit 1
            launchctl bootstrap system "$plist" || echo '原服务已还原，需重新载入。' >&2
        else
            rm -f "$plist"
        fi
    fi
    rm -rf "$temp"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
new="$temp/new"
mkdir -m 755 "$new"
install -o root -g wheel -m 755 "$stage/Trace" "$new/Trace"
[ "$(shasum -a 256 "$new/Trace" | cut -d' ' -f1)" = "$digest" ] || fail '服务文件校验失败。'
codesign --verify --strict -R='identifier "local.a1513.dictation.trace"' "$new/Trace"
pl="$new/PacketLogger.app"
ditto --noacl --noextattr --noqtn /Applications/PacketLogger.app "$pl"
chown -Rh root:wheel "$pl"
chmod -R go-w "$pl"
codesign --verify --strict --deep -R='anchor apple and identifier "com.apple.PacketLogger"' "$pl"
codesign --verify --strict -R='anchor apple and identifier "com.apple.packetlogger"' "$pl/Contents/Resources/packetlogger"
codesign --verify --strict -R='anchor apple and identifier "com.apple.PacketDecoder"' "$pl/Contents/Frameworks/PacketDecoder.framework"
cat > "$temp/job.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key>
<array><string>$dest/Trace</string><string>$account</string><string>$hash</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>5</integer>
<key>ExitTimeOut</key><integer>15</integer>
<key>ProcessType</key><string>Background</string>
<key>Umask</key><integer>63</integer>
</dict></plist>
PLIST
plutil -lint "$temp/job.plist" >/dev/null
fresh=1
if [ -d "$dest" ]; then
    fresh=0
    cp "$plist" "$temp/old.plist"
    stop_service
    changing=1
    mv "$dest" "$temp/previous"
fi
changing=1
mv "$new" "$dest"
install -o root -g wheel -m 644 "$temp/job.plist" "$plist"
launchctl enable "system/$label"
launchctl bootstrap system "$plist"
for tick in 1 2 3 4 5; do
    sleep 1
    if [ -S /var/run/local.a1513.dictation/mic ] && launchctl print "system/$label" | grep -q 'state = running'; then
        changing=0
        exit 0
    fi
done
fail '采集服务启动检查未通过，正在撤销部署。'
