"""Run with: python3 -m unittest discover -s client/tool -p 'test_*.py'."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import build_ohos


class HarmonyBuildTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.client = root / "client"
        self.project = self.client / "build" / "ohos-project"
        self.client.mkdir()
        for name in ("lib", "assets", "ohos"):
            (self.client / name).mkdir()
            (self.client / name / "source").write_text(name)
        (self.client / "pubspec.yaml").write_text(
            "name: music_client\nflutter:\n  assets:\n    - assets/playback/\n"
        )
        (self.client / "pubspec.lock").write_text("original lock")
        (self.client / "ohos" / "build-profile.json5").write_text("{}")
        for name, value in (("CLIENT", self.client), ("PROJECT", self.project)):
            patcher = patch.object(build_ohos, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_prepare_is_isolated_and_pins_all_forks(self):
        build_ohos.prepare()
        self.assertEqual((self.client / "pubspec.lock").read_text(), "original lock")
        self.assertFalse((self.client / "pubspec_overrides.yaml").exists())
        self.assertFalse((self.project / ".env").exists())
        overrides = json.loads((self.project / "pubspec_overrides.yaml").read_text())
        for dependency in overrides["dependency_overrides"].values():
            if "git" in dependency:
                self.assertRegex(dependency["git"]["ref"], r"^[0-9a-f]{40}$")
        self.assertIn("media_kit_libs_ohos_audio", overrides["dependency_overrides"])
        self.assertIn("shared_preferences_ohos", overrides["dependency_overrides"])

    def test_prepare_needs_no_config_asset_or_manifest_rewrite(self):
        original = (self.client / "pubspec.yaml").read_text()
        build_ohos.prepare()
        self.assertEqual((self.project / "pubspec.yaml").read_text(), original)
        self.assertEqual((self.client / "pubspec.yaml").read_text(), original)
        self.assertFalse((self.project / "assets" / "server.env").exists())

    def test_ui_bridges_preserve_app_sources_and_cover_transitive_imports(self):
        original = (
            "import 'package:material_ui/material_ui.dart';\n"
            'import "package:cupertino_ui/cupertino_ui.dart";\n'
        )
        source = self.client / "lib" / "main.dart"
        source.write_text(original)
        build_ohos.prepare()
        self.assertEqual(source.read_text(), original)
        self.assertEqual((self.project / "lib" / "main.dart").read_text(), original)
        overrides = json.loads((self.project / "pubspec_overrides.yaml").read_text())
        for package in ("material_ui", "cupertino_ui"):
            self.assertEqual(overrides["dependency_overrides"][package],
                             {"path": f"ohos/compat/{package}"})

    def test_refresh_removes_stale_sources_but_retains_lock(self):
        build_ohos.prepare()
        (self.project / "lib" / "deleted.dart").touch()
        (self.project / "pubspec.lock").write_text("isolated lock")
        build_ohos.prepare()
        self.assertFalse((self.project / "lib" / "deleted.dart").exists())
        self.assertEqual((self.project / "pubspec.lock").read_text(), "isolated lock")

    def test_signing_only_copied_to_build_directory(self):
        profile = self.client / "signing.local.json5"
        profile.write_text('{"private": true}')
        build_ohos.prepare(signing_profile=profile)
        self.assertEqual((self.project / "ohos" / "build-profile.json5").read_text(), profile.read_text())
        self.assertEqual((self.client / "ohos" / "build-profile.json5").read_text(), "{}")

    def test_deveco_sign_config_requires_explicit_opt_in(self):
        signing = self.client / "ohos" / ".sign" / "sign-config.json5"
        signing.parent.mkdir()
        signing.write_text('{"signingConfigs": [{"name": "test"}]}')
        material = self.client / "ohos" / "material"
        material.mkdir()
        (material / "private-key-without-extension").write_text("secret")
        (self.client / "ohos" / "music.csr").write_text("request")
        build_ohos.prepare()
        self.assertFalse((self.project / "ohos" / ".sign").exists())
        self.assertFalse((self.project / "ohos" / "material").exists())
        self.assertFalse((self.project / "ohos" / "music.csr").exists())
        build_ohos.prepare(signing_config=signing)
        copied = self.project / "ohos" / ".sign" / "sign-config.json5"
        self.assertEqual(copied.read_text(), signing.read_text())
        self.assertEqual(copied.stat().st_mode & 0o777, 0o600)

    def test_refresh_removes_legacy_server_configuration(self):
        build_ohos.prepare()
        (self.project / '.env').write_text('legacy config')
        (self.project / 'assets' / 'server.env').write_text('legacy config')
        build_ohos.prepare()
        self.assertFalse((self.project / '.env').exists())
        self.assertFalse((self.project / 'assets' / 'server.env').exists())

    def test_lfs_pointer_rejected(self):
        native = self.project / "native"
        libs = native / "ohos" / "libs" / "arm64-v8a"
        libs.mkdir(parents=True)
        config = self.project / ".dart_tool" / "package_config.json"
        config.parent.mkdir()
        config.write_text(json.dumps({"packages": [{
            "name": "media_kit_libs_ohos_audio", "rootUri": "../native/"
        }]}))
        (libs / "libmpv.so.2").write_text("version https://git-lfs.github.com/spec/v1\n")
        with self.assertRaisesRegex(ValueError, "Git LFS pointer"):
            build_ohos.verify_native_libraries()
        for name in ("libmpv.so.2", "libc++_shared.so"):
            (libs / name).write_bytes(b"\x7fELFtest")
        build_ohos.verify_native_libraries()

    def test_stock_flutter_fails_before_preparing(self):
        with patch("build_ohos.shutil.which", return_value="/usr/bin/false"), \
             patch("build_ohos.subprocess.run") as run, \
             contextlib.redirect_stderr(io.StringIO()):
            # Flutter can return success for help even when hap is unsupported.
            run.return_value.returncode = 0
            run.return_value.stdout = "Available subcommands:\n  apk  Build APK\n"
            with self.assertRaises(SystemExit):
                build_ohos.main(["--flutter", "flutter"])
        self.assertFalse(self.project.exists())


if __name__ == "__main__":
    unittest.main()
