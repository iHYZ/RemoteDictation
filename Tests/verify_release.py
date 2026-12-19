"""Audit both product archives without deploying or restarting a service."""
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess as sp
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import manage

VERSION = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())["CFBundleShortVersionString"]
DIST = Path(sys.argv[1] if len(sys.argv) > 1 else "dist").resolve()
SYSTEM = "/usr/bin:/bin:/usr/sbin:/sbin"


def inspect_package(work, mode):
    name = f"RemoteDictation-{VERSION}-arm64" if mode == "install" else f"RemoteDictation-Uninstall-{VERSION}"
    package = DIST / (name + ".pkg")
    directory = work / mode
    sp.run(["pkgutil", "--expand-full", package, directory], check=True)
    dist = ET.parse(directory / "Distribution")
    assert dist.find("options").get("hostArchitectures") == "arm64"
    assert dist.find(".//os-version").get("min") == "26.0"
    assert dist.find("domains").get("enable_anywhere") == "false"
    component = directory / "Component.pkg"
    info = ET.parse(component / "PackageInfo").getroot()
    assert info.get("identifier") == manage.APP_ID + "." + mode
    assert info.get("version") == VERSION and info.get("auth") == "root"
    assert info.find("scripts/postinstall").get("file") == "./postinstall"
    scripts = component / "Scripts"
    assert (scripts / "operation").read_text().strip() == mode
    expected = {"operation", "service.sh", "user.sh", "postinstall"}
    if mode == "install":
        expected.update({"Trace", "RemoteDictation.app"})
    assert {p.name for p in scripts.iterdir()} == expected
    assert os.access(scripts / "postinstall", os.X_OK)
    for script in ["service.sh", "user.sh", "postinstall"]:
        source = ROOT / ("scripts" if script == "service.sh" else "Packaging") / script
        assert (scripts / script).read_bytes() == source.read_bytes()
        sp.run(["/bin/sh" if script == "service.sh" else "/bin/bash", "-n", scripts / script], check=True)
    for f in directory.rglob("*"):
        assert not f.is_symlink()
        if f.is_file() and f.name != "ggml-small.bin":
            assert f.suffix not in (".pklg", ".wav", ".log", ".mobileconfig", ".pyc", ".key", ".pem")
            assert not re.search(rb"/Users/|/private/var/folders/|/Volumes/|BEGIN .*PRIVATE KEY", f.read_bytes()), f
    print("Inspected", package.name, flush=True)
    return scripts


def audit_app(scripts):
    bundle = scripts / "RemoteDictation.app"
    manage.verify_signature(bundle, f'identifier "{manage.APP_ID}"')
    manage.verify_signature(scripts / "Trace", f'identifier "{manage.APP_ID}.trace"')
    contents = bundle / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    assert info["CFBundleShortVersionString"] == VERSION and info["BundledWhisper"]
    assert "HomebrewPrefix" not in info
    assert info["LSMinimumSystemVersion"] == "26.0"
    resources = contents / "Resources"
    assert manage.sha256(resources / "ggml-small.bin") == manage.MODEL_HASH
    assert (resources / "LICENSE").read_bytes() == (ROOT / "LICENSE").read_bytes()
    for item in ["whisper.cpp", "miniaudio", "stb_vorbis", "Whisper-model", "Speex", "PortAudio"]:
        assert (resources / "LICENSES" / (item + ".txt")).stat().st_size > 750
    for exe in (scripts / "Trace", contents / "MacOS/RemoteDictation", contents / "MacOS/whisper-cli"):
        assert os.access(exe, os.X_OK)
        assert sp.check_output(["lipo", "-archs", exe]).strip() == b"arm64"
        libs = sp.check_output(["otool", "-L", exe], text=True).splitlines()[1:]
        assert libs and all(x.strip().startswith(("/System/Library/", "/usr/lib/")) for x in libs)
    details = sp.check_output(["codesign", "-dvvv", bundle], stderr=sp.STDOUT)
    return re.search(rb"^CDHash=([0-9a-f]{40})$", details, re.MULTILINE)[1].decode()


def simulate(work, scripts, signature):
    # No sudo, open, launchctl, live preferences or process control during tests.
    home = work / "临时用户 Home"
    home.mkdir()
    env = {"HOME": str(home), "PATH": SYSTEM, "TMPDIR": str(work), "LANG": "en_US.UTF-8"}
    stage = work / "rdpkg.Test1234"
    stage.mkdir()
    install = home / "Applications" / manage.BUNDLE
    login = home / "Library/LaunchAgents/local.a1513.dictation.login.plist"
    shutil.move(scripts / "RemoteDictation.app", stage / manage.BUNDLE)
    text = (scripts / "user.sh").read_text()
    text = text.replace("if pgrep ", "if false ").replace("/usr/bin/open -g", "/usr/bin/true -g")
    text = text.replace('launchctl bootout ', 'true ').replace('defaults delete ', 'true ')
    assert "launchctl " not in text and "defaults " not in text and "/usr/bin/open -g" not in text
    test_script = stage / "mock-user.sh"
    test_script.write_text(text)

    def user(action, digest=signature, success=True):
        p = sp.run(["/bin/bash", test_script, action, stage, digest], cwd=home, env=env,
                   stdout=sp.PIPE, stderr=sp.STDOUT)
        assert (p.returncode == 0) == success, (action, p.stdout.decode())

    user("prepare", "0" * 40, False)
    assert not install.exists() and not login.exists()
    user("prepare")
    assert plistlib.loads(login.read_bytes())["ProgramArguments"] == ["/usr/bin/open", "-g", str(install)]
    user("rollback")
    assert not install.exists() and not login.exists()
    user("prepare")
    user("finish")
    sample = ROOT / "build/whisper-upstream/samples/jfk.wav"
    exe = install / "Contents/MacOS/RemoteDictation"
    result = sp.check_output([exe, "--transcribe", sample], env=env, cwd=home, timeout=90)
    assert b"country" in result.lower() or "国家" in result.decode(), "offline ASR failed"
    login.unlink()
    (install / "previous").touch()
    user("prepare")
    assert not login.exists() and not (install / "previous").exists()
    user("rollback")
    assert not login.exists() and (install / "previous").exists()
    user("remove")
    assert not install.exists()
    print("Passed offline transcription, install, CDHash mismatch, rollback, login preference and removal")


if __name__ == "__main__":
    assert __debug__ and os.getuid() != 0
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        inspect_package(work, "uninstall")
        scripts = inspect_package(work, "install")
        simulate(work, scripts, audit_app(scripts))
