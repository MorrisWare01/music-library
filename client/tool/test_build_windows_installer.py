import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import build_windows_installer as build


def pe_binary(machine=b'\x64\x86'):
    return b'MZ' + bytes(58) + (64).to_bytes(4, 'little') + b'PE\0\0' + machine


class WindowsInstallerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bundle = self.root / 'release'
        self.runtime = self.root / 'runtime'
        self.runtime.mkdir()
        for relative in (*build.REQUIRED_FILES, 'tray_manager_plugin.dll',
                         'data/flutter_assets/assets/sample.bin'):
            path = self.bundle / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(pe_binary() if path.suffix in ('.exe', '.dll') else b'bundle-data')
        for name in (*build.RUNTIME_DLLS, 'msvcp140_atomic_wait.dll'):
            (self.runtime / name).write_bytes(pe_binary())

    def test_validates_version_and_windows_resource_limits(self):
        self.assertEqual(build.validate_version('0.2.1', 1001), '0.2.1')
        for version, number in [('v0.2.1', 1), ('01.2.1', 1), ('0.2.1-beta', 1),
                                ('0.2.1\nmalicious', 1), ('65536.0.0', 1),
                                ('0.2.1', 0), ('0.2.1', 65536)]:
            with self.subTest(version=version, number=number):
                with self.assertRaises(ValueError):
                    build.validate_version(version, number)

    def test_prepare_only_writes_version_metadata(self):
        env = self.root / 'github-env'
        build.prepare_config('0.2.1', 1001, github_env=env)
        self.assertEqual(env.read_text(), 'APP_VERSION=0.2.1\nAPP_BUILD_NUMBER=1001\n')
        self.assertFalse((self.root / '.env').exists())

    def test_invalid_version_does_not_write_metadata(self):
        env = self.root / 'github-env'
        with self.assertRaises(ValueError):
            build.prepare_config('bad-version', 1001, github_env=env)
        self.assertFalse(env.exists())

    def test_stages_entire_bundle_and_runtime_without_mutating_source(self):
        target = self.root / 'stage'
        build.stage_bundle(self.bundle, self.runtime, target)
        for relative in (*build.REQUIRED_FILES, 'tray_manager_plugin.dll',
                         'data/flutter_assets/assets/sample.bin',
                         *build.RUNTIME_DLLS, 'msvcp140_atomic_wait.dll'):
            self.assertTrue((target / relative).is_file(), relative)
        self.assertFalse((self.bundle / 'vcruntime140.dll').exists())
        self.assertEqual((self.bundle / 'music_client.exe').read_bytes(), pe_binary())

    def test_incomplete_bundle_or_runtime_fails_before_staging(self):
        (self.bundle / 'libmpv-2.dll').unlink()
        with self.assertRaisesRegex(ValueError, 'libmpv-2.dll'):
            build.stage_bundle(self.bundle, self.runtime, self.root / 'stage')
        (self.bundle / 'libmpv-2.dll').write_bytes(pe_binary())
        (self.runtime / 'vcruntime140_1.dll').unlink()
        with self.assertRaisesRegex(ValueError, 'vcruntime140_1.dll'):
            build.stage_bundle(self.bundle, self.runtime, self.root / 'stage')
        self.assertFalse((self.root / 'stage').exists())

    def test_missing_plugins_and_existing_stage_are_rejected(self):
        (self.bundle / 'tray_manager_plugin.dll').unlink()
        with self.assertRaisesRegex(ValueError, 'plugin'):
            build.stage_bundle(self.bundle, self.runtime, self.root / 'stage')
        (self.bundle / 'tray_manager_plugin.dll').write_bytes(pe_binary())
        stage = self.root / 'stage'
        stage.mkdir()
        with self.assertRaisesRegex(ValueError, 'must not exist'):
            build.stage_bundle(self.bundle, self.runtime, stage)

    def test_wrong_architecture_runtime_is_not_packaged_as_x64(self):
        (self.runtime / 'vcruntime140.dll').write_bytes(pe_binary(b'\x4c\x01'))
        with self.assertRaisesRegex(ValueError, 'x64 PE'):
            build.stage_bundle(self.bundle, self.runtime, self.root / 'stage')
        self.assertFalse((self.root / 'stage').exists())

    def test_package_uses_separate_arguments_and_generates_sha256(self):
        compiler = self.root / 'Inno Setup' / 'ISCC.exe'
        compiler.parent.mkdir()
        compiler.write_bytes(b'compiler')
        output = self.root / 'output with spaces'
        seen = []

        def compile_installer(arguments, check):
            self.assertTrue(check)
            self.assertEqual(arguments[0], str(compiler.resolve()))
            stage = Path(next(a for a in arguments if a.startswith('/DBundleDir='))
                         .removeprefix('/DBundleDir='))
            self.assertTrue((stage / 'vcruntime140.dll').exists())
            seen.append(stage)
            (output / 'music-windows-x64-0.2.1-setup.exe').write_bytes(b'installer')

        with patch.object(build.subprocess, 'run', side_effect=compile_installer):
            installer = build.package('0.2.1', 1001, self.bundle, self.runtime,
                                      compiler, output)
        self.assertFalse(seen[0].exists())
        digest = hashlib.sha256(b'installer').hexdigest()
        self.assertEqual(installer.with_suffix('.exe.sha256').read_text(),
                         f'{digest}  {installer.name}\n')

    def test_inno_failure_cleans_temporary_bundle(self):
        compiler = self.root / 'ISCC.exe'
        compiler.write_bytes(b'compiler')
        seen = []

        def fail(arguments, check):
            seen.append(Path(next(a for a in arguments if a.startswith('/DBundleDir='))
                             .removeprefix('/DBundleDir=')))
            raise build.subprocess.CalledProcessError(1, arguments)

        with patch.object(build.subprocess, 'run', side_effect=fail):
            with self.assertRaises(build.subprocess.CalledProcessError):
                build.package('0.2.1', 1001, self.bundle, self.runtime,
                              compiler, self.root / 'output')
        self.assertFalse(seen[0].exists())


if __name__ == '__main__':
    unittest.main()
