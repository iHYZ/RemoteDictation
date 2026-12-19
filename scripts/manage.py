"""Install a locally built app and the matching, code-pinned launch daemon."""
import argparse
import hashlib
import os
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "遥控听写.app"
APP_ID = "local.a1513.dictation"
APP = Path.home() / "Applications" / BUNDLE
AGENT = Path.home() / "Library/LaunchAgents" / (APP_ID + ".login.plist")
PACKETLOGGER = Path("/Applications/PacketLogger.app")
MODEL = Path.home() / ".cache/whisper/ggml-small.bin"
MODEL_URL = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin"
MODEL_HASH = "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
UID = os.getuid()


def sha256(path):
    checksum = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def verify_signature(path, requirement):
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep",
                    "-R=" + requirement, path], check=True)


def check_packetlogger():
    if not (PACKETLOGGER / "Contents/Resources/packetlogger").is_file():
        raise RuntimeError(
            "请从 Apple 下载 Additional Tools for Xcode，解压后将 PacketLogger.app "
            "放入 /Applications，再重新运行。\n"
            "https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode"
        )
    verify_signature(PACKETLOGGER, 'anchor apple and identifier "com.apple.PacketLogger"')
    verify_signature(PACKETLOGGER / "Contents/Resources/packetlogger",
                     'anchor apple and identifier "com.apple.packetlogger"')
    verify_signature(PACKETLOGGER / "Contents/Frameworks/PacketDecoder.framework",
                     'anchor apple and identifier "com.apple.PacketDecoder"')
    print("已验证 Apple PacketLogger 签名。")


def prepare_model(download):
    if MODEL.is_file():
        if sha256(MODEL) != MODEL_HASH:
            raise RuntimeError(f"{MODEL} 与预期模型不符，请将原文件移走后重试。")
        print("已验证 Whisper small 多语言模型。")
        return
    if not download:
        raise RuntimeError(f"未找到 {MODEL}，安装时会下载。")
    MODEL.parent.mkdir(parents=True, exist_ok=True)
    print("从 Hugging Face 下载 Whisper small 多语言模型，约 465 MiB。", flush=True)
    with tempfile.TemporaryDirectory(dir=MODEL.parent) as stage:
        tmp = Path(stage) / MODEL.name
        subprocess.run(["/usr/bin/curl", "--fail", "--location", "--proto", "=https",
                        "--retry", "3", "--connect-timeout", "20", "--progress-bar",
                        "--output", tmp, MODEL_URL], check=True)
        if sha256(tmp) != MODEL_HASH:
            raise RuntimeError("下载的模型校验失败，未写入缓存。")
        os.link(tmp, MODEL)


def verify_build():
    app = ROOT / "build" / BUNDLE
    trace = ROOT / "build/Trace"
    verify_signature(app, f'identifier "{APP_ID}"')
    verify_signature(trace, f'identifier "{APP_ID}.trace"')
    details = subprocess.check_output(["/usr/bin/codesign", "-dvvv", app],
                                      stderr=subprocess.STDOUT)
    match = re.search(rb"^CDHash=([0-9a-f]{40})$", details, re.MULTILINE)
    if not match:
        raise RuntimeError("无法读取本机构建签名。")
    return match[1].decode(), sha256(trace)


def admin(operation, *args):
    # The script text is passed by value. The root process opens no script in
    # the user checkout. The binary copied out of staging is checked separately.
    script = (ROOT / "scripts/service.sh").read_text()
    params = shlex.join([operation, str(UID), *args])
    command = "set -- " + params + "\n" + script
    action = "安装或更新" if operation == "install" else "卸载"
    prompt = f"遥控听写需要{action}专用的本机蓝牙采集服务。"
    apple = f'''on run argv
        do shell script (item 1 of argv) with administrator privileges with prompt "{prompt}"
    end run'''
    p = subprocess.run(["/usr/bin/osascript", "-e", apple, command],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode:
        raise RuntimeError(p.stderr.strip() or "系统授权未完成。")


def validate_existing():
    if UID < 501 or Path("/dev/console").stat().st_uid != UID:
        raise RuntimeError("请从当前登录用户的桌面运行。")
    for path in (APP, AGENT):
        if path.is_symlink():
            raise RuntimeError(f"发现符号链接，请先检查 {path}。")
    if APP.exists():
        with (APP / "Contents/Info.plist").open("rb") as f:
            if plistlib.load(f).get("CFBundleIdentifier") != APP_ID:
                raise RuntimeError(f"存在其他同名应用，已停止操作。请检查 {APP}。")
    if AGENT.exists():
        with AGENT.open("rb") as f:
            if plistlib.load(f).get("Label") != APP_ID + ".login":
                raise RuntimeError(f"登录项冲突，请检查 {AGENT}。")


def running():
    return subprocess.run(["/usr/bin/pgrep", "-U", str(UID), "-x", "RemoteDictation"],
                          stdout=subprocess.DEVNULL).returncode == 0


def stop_installed():
    if not running():
        return False
    # Only terminate the copy at the known location, never a development instance.
    control = ROOT / "build" / BUNDLE / "Contents/MacOS/RemoteDictation"
    if control.is_file():
        subprocess.run([control, "--quit-installed"], check=True)
        for _ in range(40):
            if not running():
                return True
            time.sleep(0.2)
    raise RuntimeError("请先从菜单栏退出「遥控听写」，再重试。")


def login_spec():
    return {"Label": APP_ID + ".login", "ProgramArguments": ["/usr/bin/open", "-g", str(APP)],
            "RunAtLoad": True, "LimitLoadToSessionType": "Aqua"}


def install():
    validate_existing()
    cdhash, digest = verify_build()
    APP.parent.mkdir(parents=True, exist_ok=True)
    AGENT.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="a1513-", dir="/private/tmp") as stage, \
            tempfile.TemporaryDirectory(dir=APP.parent) as directory:
        shutil.copyfile(ROOT / "build/Trace", Path(stage) / "Trace")
        candidate = Path(directory) / BUNDLE
        backup = Path(directory) / "previous.app"
        shutil.copytree(ROOT / "build" / BUNDLE, candidate)
        verify_signature(candidate, f'identifier "{APP_ID}" and cdhash H"{cdhash}"')
        previous = AGENT.read_bytes() if AGENT.exists() else None
        first = not APP.exists()
        active = stop_installed()
        try:
            if not first:
                APP.rename(backup)
            candidate.rename(APP)
            # Preserve a user's explicit choice to disable automatic login.
            if first or previous is not None:
                with tempfile.NamedTemporaryFile(dir=AGENT.parent, delete=False) as f:
                    plistlib.dump(login_spec(), f)
                os.replace(f.name, AGENT)
            admin("install", stage, digest, cdhash)
        except BaseException:
            if not candidate.exists():
                APP.rename(candidate)
            if backup.exists():
                backup.rename(APP)
            if previous is not None:
                AGENT.write_bytes(previous)
            else:
                AGENT.unlink(missing_ok=True)
            if active and APP.exists():
                subprocess.run(["/usr/bin/open", "-g", APP])
            raise
    subprocess.run(["/usr/bin/open", "-g", APP], check=True)
    print("已安装并启动", APP)
    print("请在「系统设置 → 隐私与安全性 → 辅助功能」允许遥控听写。")


def uninstall():
    validate_existing()
    if running():
        raise RuntimeError("请先从菜单栏退出「遥控听写」，再卸载。")
    admin("uninstall")
    subprocess.run(["/bin/launchctl", "bootout", f"gui/{UID}/{APP_ID}.login"],
                   stderr=subprocess.DEVNULL)
    AGENT.unlink(missing_ok=True)
    if APP.exists():
        shutil.rmtree(APP)
    subprocess.run(["/usr/bin/defaults", "delete", APP_ID], stderr=subprocess.DEVNULL)
    print("已卸载应用、登录项和专用服务。保留模型、日志、PacketLogger 和 Homebrew 依赖。")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["check", "packetlogger", "model", "install", "uninstall"])
    action = parser.parse_args().action
    if action in ("check", "packetlogger"):
        check_packetlogger()
    if action in ("check", "model"):
        prepare_model(action == "model")
    if action == "install":
        install()
    elif action == "uninstall":
        uninstall()


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError, plistlib.InvalidFileException) as exc:
        sys.exit(f"操作未完成  {exc}")
