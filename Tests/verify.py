"""No Bluetooth, personal recordings, admin privileges or network needed."""
import argparse
import contextlib
import io
import plistlib
import struct
import subprocess as sp
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import manage

BUILD = ROOT / "build"
TRACE = BUILD / "Trace"
APP = BUILD / manage.BUNDLE / "Contents/MacOS/RemoteDictation"


def acl(body, link=64, boundary=2, declared=None, direction="RECV"):
    n = len(body) if declared is None else declared
    packet = struct.pack("<HH", link | (boundary << 12), n) + body
    return f"test  0x{link:04x}  {direction}  {packet.hex(' ')}\n".encode()


START = acl(bytes.fromhex("05 00 04 00 12 1d 00 98 01"), boundary=0, direction="SEND")


def parse(data):
    return sp.run([TRACE, "--check-parser"], input=data, capture_output=True)


class Protocol(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        prefix = Path(sp.check_output(["brew", "--prefix", "speex"], text=True).strip())
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "tone"
            sp.run(["xcrun", "clang", ROOT / "Tests/GenerateFrame.c", "-I", prefix / "include",
                    prefix / "lib/libspeex.a", "-o", exe], check=True)
            encoded = sp.check_output([exe])
        cls.frame = b"\x10\x10" + encoded + struct.pack("<HIf", 70, 0, 0.02)
        cls.sdu = bytes.fromhex("55 00 04 00 1b 23 00") + cls.frame

    def test_interleaved_links_and_speex(self):
        pieces = [acl(self.sdu[i:i+27], boundary=1 if i else 2) for i in range(0, 89, 27)]
        p = parse(START + pieces[0] + acl(self.sdu, link=65) + b"".join(pieces[1:]))
        self.assertEqual(p.returncode, 0)
        self.assertEqual(p.stdout, self.frame)
        pcm = sp.check_output([APP, "--decode"], input=p.stdout)
        self.assertGreater(max(map(abs, struct.unpack("<320h", pcm))), 50)

    def test_packetlogger_coalesced_length(self):
        p = parse(START + acl(self.sdu, declared=27))
        self.assertEqual(p.stdout, self.frame)

    def test_reject_unrelated_and_incomplete_traffic(self):
        cases = [acl(self.sdu), START + acl(self.sdu, link=65), START + acl(self.sdu[:-1]),
                 START + acl(self.sdu, boundary=1), START + acl(self.sdu.replace(b"\x1b\x23", b"\x1b\x24")),
                 START + acl(self.sdu[:79] + b"\x45" + self.sdu[80:])]
        for stream in cases:
            p = parse(stream)
            self.assertEqual((p.returncode, p.stdout), (1, b""))


class Packaging(unittest.TestCase):
    def test_app_identity_and_startup(self):
        cdhash, digest = manage.verify_build()
        self.assertEqual(len(digest), 64)
        manage.verify_signature(BUILD / manage.BUNDLE, f'cdhash H"{cdhash}"')
        spec = manage.login_spec()
        self.assertTrue(spec["RunAtLoad"])
        self.assertEqual(spec["ProgramArguments"][-1], str(manage.APP))
        info = plistlib.loads((APP.parents[1] / "Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], manage.APP_ID)
        self.assertTrue(info["LSUIElement"])
        self.assertTrue((APP.parents[1] / "Resources/AppIcon.icns").is_file())
        for license_path in ("LICENSE", "LICENSES/Speex.txt", "LICENSES/PortAudio.txt"):
            self.assertEqual((APP.parents[1] / "Resources" / license_path).read_bytes(),
                             (ROOT / license_path).read_bytes())

    def test_installer_syntax(self):
        for file in ("Install.command", "Uninstall.command", "install.sh", "build.sh"):
            sp.run(["/bin/bash", "-n", ROOT / file], check=True)
        sp.run(["/bin/sh", "-n", ROOT / "scripts/service.sh"], check=True)


class Installer(unittest.TestCase):
    def setUp(self):
        # Exercise real filesystem moves, signature checks and login plist writes.
        # Keep live application, preferences and launchd state out of the test.
        scope = contextlib.ExitStack()
        self.addCleanup(scope.close)
        temp = Path(scope.enter_context(tempfile.TemporaryDirectory())) / "含 空格"
        self.app = temp / "Applications" / manage.BUNDLE
        self.agent = temp / "Library/LaunchAgents/login.plist"
        scope.enter_context(mock.patch.multiple(manage, APP=self.app, AGENT=self.agent))
        scope.enter_context(mock.patch.object(manage, "running", return_value=False))
        scope.enter_context(mock.patch.object(manage, "stop_installed", return_value=False))
        scope.enter_context(mock.patch.object(manage, "validate_existing"))
        self.admin = scope.enter_context(mock.patch.object(manage, "admin"))
        scope.enter_context(contextlib.redirect_stdout(io.StringIO()))
        original = sp.run

        def without_system_changes(args, **kwargs):
            if args[0] in {"/usr/bin/open", "/usr/bin/defaults", "/bin/launchctl"}:
                return sp.CompletedProcess(args, 0)
            if args[0] != "/usr/bin/codesign":
                self.fail(f"Unexpected command during installer simulation: {args[0]}")
            return original(args, **kwargs)

        scope.enter_context(mock.patch.object(sp, "run", side_effect=without_system_changes))

    def test_new_install_and_preserved_login_preference(self):
        manage.install()
        self.assertEqual(plistlib.loads(self.agent.read_bytes())["ProgramArguments"][-1], str(self.app))
        self.agent.unlink()
        manage.install()
        self.assertFalse(self.agent.exists())
        self.assertEqual(self.admin.call_count, 2)

    def test_cancel_update_restores_app_and_agent(self):
        manage.install()
        prior = self.agent.read_bytes()
        marker = self.app / "marker"
        marker.write_text("previous")
        self.admin.side_effect = RuntimeError("cancel")
        with self.assertRaisesRegex(RuntimeError, "cancel"):
            manage.install()
        self.assertEqual(marker.read_text(), "previous")
        self.assertEqual(self.agent.read_bytes(), prior)

    def test_cancel_first_install(self):
        self.admin.side_effect = RuntimeError("cancel")
        with self.assertRaisesRegex(RuntimeError, "cancel"):
            manage.install()
        self.assertFalse(self.agent.exists())
        self.assertFalse(self.app.exists())

    def test_uninstall_requires_successful_service_removal(self):
        manage.install()
        self.admin.side_effect = RuntimeError("cancel")
        with self.assertRaisesRegex(RuntimeError, "cancel"):
            manage.uninstall()
        self.assertTrue(self.app.exists() and self.agent.exists())
        self.admin.side_effect = None
        manage.uninstall()
        self.admin.assert_called_with("uninstall")
        self.assertFalse(self.app.exists())
        self.assertFalse(self.agent.exists())

    def test_existing_model_mismatch_keeps_user_file(self):
        model = self.app.parent.parent / "model.bin"
        model.parent.mkdir(parents=True, exist_ok=True)
        model.write_bytes(b"custom model")
        with mock.patch.object(manage, "MODEL", model):
            with self.assertRaisesRegex(RuntimeError, "与预期模型不符"):
                manage.prepare_model(download=True)
        self.assertEqual(model.read_bytes(), b"custom model")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wav", type=Path, help="附加测试，用本机模型转写指定 WAV 并显示结果")
    args = parser.parse_args()
    run = unittest.main(argv=[sys.argv[0]], exit=False, verbosity=2)
    if not run.result.wasSuccessful():
        sys.exit(1)
    if args.wav:
        sp.run([APP, "--transcribe", args.wav], check=True)
