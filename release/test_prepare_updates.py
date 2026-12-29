"""Release safety checks; no signing keys or platform tools required."""
import hashlib
import json
import plistlib
import runpy
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("prepare-updates.py")


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.notes = self.root / "notes.txt"
        self.notes.write_text("Release notes")
        self.out = self.root / "out"

    def run_release(self, *arguments):
        with patch.object(Path, "home", return_value=self.root), \
                patch.object(sys, "argv", [str(SCRIPT), "release-2026.11", str(self.notes),
                                       "--out", str(self.out), *map(str, arguments)]):
            runpy.run_path(str(SCRIPT), run_name="__main__")

    def windows_zip(self, identity="WinDeck"):
        path = self.root / "portable.zip"
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("WinDeck.exe", "launcher")
            archive.writestr("current/WinDeck.exe", "application")
            archive.writestr(".portable", "")
            archive.writestr("current/sq.version", f'<package xmlns="urn:nuspec"><metadata>'
                             f'<id>{identity}</id><version>1.2.2</version></metadata></package>')
        return path

    def mac_app(self):
        app = self.root / "Original.app"
        (app / "Contents").mkdir(parents=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
            SUPublicEDKey="public-key", CFBundleVersion="7", CFBundleShortVersionString="1.2.2",
            LSMinimumSystemVersion="26.5")))
        return app

    def test_scoop_hash_version_and_tag_are_from_artifacts(self):
        package = self.windows_zip()
        self.run_release("--windows-zip", package)
        result = json.loads((self.out / "MacDeck-scoop/bucket/windeck.json").read_text())
        self.assertEqual(result["version"], "1.2.2")
        artifact = result["architecture"]["64bit"]
        self.assertIn("/release-2026.11/WinDeck-win-Portable.zip", artifact["url"])
        self.assertEqual(artifact["hash"], hashlib.sha256(package.read_bytes()).hexdigest())
        self.assertEqual(result["bin"], "WinDeck.exe")
        self.assertEqual(result["license"], "AGPL-3.0-only")
        self.assertNotIn("installer", result)

    def test_reject_wrong_windows_identity(self):
        with self.assertRaisesRegex(SystemExit, "identity"):
            self.run_release("--windows-zip", self.windows_zip("AnotherApp"))
        self.assertFalse((self.out / "MacDeck-scoop").exists())

    def test_sign_and_verify_before_packaging_same_staged_app(self):
        app = self.mac_app()
        calls = []

        def run(command, **kwargs):
            command = list(map(str, command))
            calls.append(command)
            if command[0] == "ditto" and command[1] != "-c":
                Path(command[-1]).mkdir()
            elif command[0] == "codesign" and "--sign" in command:
                bundled = Path(command[-1]) / "Contents/Resources/LICENSE"
                self.assertEqual(bundled.read_bytes(), (SCRIPT.parents[1] / "LICENSE").read_bytes())
                installer = bundled.with_name("com.jk.macdeck.streamDeckPlugin")
                self.assertEqual(installer.read_bytes(), (self.out / installer.name).read_bytes())
                with zipfile.ZipFile(installer) as archive:
                    plugin = SCRIPT.parents[1] / "plugins/com.jk.macdeck.sdPlugin"
                    self.assertEqual(set(archive.namelist()), {p.relative_to(plugin.parent).as_posix()
                        for p in plugin.rglob("*") if p.is_file() and not p.name.startswith(".")})
                    for name in archive.namelist():
                        self.assertEqual(archive.read(name), (plugin.parent / name).read_bytes())
            elif command[0] == "ditto" or command[0] == "hdiutil":
                Path(command[-1]).write_bytes(b"packaged signed app")

        with patch("subprocess.check_output", side_effect=["public-key", plistlib.dumps({}), "signature"]), \
                patch("subprocess.run", side_effect=run):
            self.run_release("--app", app)
        sign, verify, archive, dmg = calls[1:5]
        self.assertEqual(sign[:5], ["codesign", "--force", "--deep", "--sign", "-"])
        self.assertEqual(verify[:4], ["codesign", "--verify", "--deep", "--strict"])
        self.assertEqual(sign[-1], verify[-1])
        self.assertEqual(verify[-1], archive[-2])
        self.assertEqual(str(Path(sign[-1]).parent), dmg[dmg.index("-srcfolder") + 1])
        self.assertNotEqual(sign[-1], str(app))
        cask = (self.out / "homebrew-macdeck/Casks/macdeck.rb").read_text()
        self.assertIn('version "1.2.2"', cask)
        self.assertIn('/release-2026.11/MacDeck.dmg', cask)
        self.assertIn('MacOSVersion.new("26.5")', cask)
        self.assertIn(hashlib.sha256((self.out / "MacDeck.dmg").read_bytes()).hexdigest(), cask)

    def test_debug_permission_stops_release(self):
        entitlements = plistlib.dumps({"com.apple.security.get-task-allow": True})
        with patch("subprocess.check_output", side_effect=["public-key", entitlements]), patch("subprocess.run"):
            with self.assertRaisesRegex(SystemExit, "get-task-allow"):
                self.run_release("--app", self.mac_app())
        self.assertFalse((self.out / "MacDeck-update.zip").exists())

    def test_signing_failure_stops_release(self):
        with patch("subprocess.check_output", return_value="public-key"), \
                patch("subprocess.run", side_effect=[None, subprocess.CalledProcessError(1, "codesign")]):
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_release("--app", self.mac_app())
        self.assertFalse((self.out / "MacDeck-update.zip").exists())
        self.assertFalse((self.out / "homebrew-macdeck").exists())

    def test_pinned_identity_must_match_before_packaging(self):
        app = self.mac_app()
        pin = self.root / "Library/Application Support/MacDeck Signing/identity.sha1"
        pin.parent.mkdir(parents=True)
        pin.write_text("-")
        with self.assertRaisesRegex(SystemExit, "signing identity"):
            self.run_release("--app", app)
        pin.write_text("AB" * 20 + "\n")
        with patch("subprocess.check_output", return_value="public-key"), \
                patch("subprocess.run", side_effect=[None, None, subprocess.CalledProcessError(1, "codesign")]) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_release("--app", app)
        self.assertEqual(run.call_args_list[1].args[0][4], "AB" * 20)
        self.assertIn('=identifier "com.jk.MacDeck" and certificate leaf = H"' + "AB" * 20 + '"',
                      run.call_args.args[0])
        self.assertFalse((self.out / "MacDeck-update.zip").exists())

    def test_only_original_channel_signer_can_create_a_feed(self):
        apk = self.root / "candidate.apk"
        apk.write_bytes(b"signed")
        signer = "c1ff25da98e1818f0c0976a4d446cdfd72bb8615e5bfcd333bb344403d0faea0"
        with patch("subprocess.run") as run, patch("subprocess.check_output") as badging:
            run.return_value.stdout = "Signer #1 certificate SHA-256 digest: " + "0" * 64
            with self.assertRaisesRegex(SystemExit, "signer"):
                self.run_release("--apk", apk)
            run.return_value.stdout = "V2 Signer: certificate SHA-256 digest: " + signer + "\n"
            good = "package: name='com.example.macdeck' versionCode='5' versionName='1.4.0'"
            for metadata in (good.replace("macdeck", "macdeck.preview"), good.replace("5", "1"),
                             good.replace("com.", "comX"), good + "\napplication-debuggable"):
                badging.return_value = metadata
                with self.assertRaises(SystemExit):
                    self.run_release("--apk", apk)
            self.assertFalse((self.out / "android-update.json").exists())
            badging.return_value = good
            self.run_release("--apk", apk)
            run.return_value.stdout = "V3.0 Signer: certificate SHA-256 digest: ffcc5759006b7f25f6bea9f301eef23ff67c4c5b0e3d014463c7c9269eddae84"
            with self.assertRaises(SystemExit):
                self.run_release("--apk", apk)
            badging.return_value = good.replace("macdeck", "macdeck.preview")
            self.run_release("--apk", apk)
            self.assertEqual((self.out / "MacDeck-Mobile.apk").read_bytes(), apk.read_bytes())
            self.assertTrue((self.out / "android-mobile-update.json").exists())
        manifest = json.loads((self.out / "android-update.json").read_text())
        self.assertEqual((manifest["versionCode"], manifest["versionName"]), (5, "1.4.0"))
        self.assertEqual(manifest["sha256"], hashlib.sha256(apk.read_bytes()).hexdigest())

    def test_invalid_apk_signature_stops_release(self):
        apk = self.root / "unsigned.apk"
        apk.write_bytes(b"unsigned")
        with patch("subprocess.run", side_effect=subprocess.CalledProcessError(1, "apksigner")):
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_release("--apk", apk)
        self.assertFalse((self.out / "android-update.json").exists())


if __name__ == "__main__":
    unittest.main()
