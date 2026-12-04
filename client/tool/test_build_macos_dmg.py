from pathlib import Path
import plistlib
import hashlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import build_macos_dmg as build


class MacOSDmgTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        # macOS /var is a symlink to /private/var; compare canonical paths.
        self.root = Path(self.temp.name).resolve()
        self.app = self.root / '音乐库.app'
        self.main = self.app / 'Contents/MacOS/音乐库'
        self.mpv = self.app / 'Contents/Frameworks/libmpv.framework/libmpv'
        self.manifest = self.app / 'Contents/Frameworks/App.framework/Resources/flutter_assets/AssetManifest.bin'
        for path in [self.main, self.mpv, self.manifest]:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'\xcf\xfa\xed\xfe' if path != self.manifest else b'assets')
        self.info = self.app / 'Contents/Info.plist'
        self.write_info()
        self.architectures = 'arm64 x86_64'
        self.dependency = '@rpath/libmpv.framework/libmpv'
        self.commands = []
        mock = patch.object(build, 'run', side_effect=self.native)
        mock.start()
        self.addCleanup(mock.stop)

    def write_info(self, **updates):
        values = {'CFBundleIdentifier': 'com.morrisware.music',
                  'CFBundleExecutable': '音乐库',
                  'CFBundleShortVersionString': '0.2.1', 'CFBundleVersion': '1001'}
        values.update(updates)
        self.info.write_bytes(plistlib.dumps(values))

    def native(self, arguments, **kwargs):
        arguments = [str(a) for a in arguments]
        self.commands.append(arguments)
        if arguments[0] == '/usr/bin/lipo':
            return subprocess.CompletedProcess(arguments, 0, self.architectures)
        if arguments[0] == '/usr/bin/otool':
            return subprocess.CompletedProcess(arguments, 0,
                f'{arguments[-1]}:\n\t{self.dependency} (compatibility version 1.0.0)\n'
                '\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n')
        return subprocess.CompletedProcess(arguments, 0, '')

    def test_accepts_both_target_architectures_only_after_native_validation(self):
        for arch in ['arm64', 'x64']:
            binaries = build.validate_app(self.app, arch, '0.2.1', 1001)
            self.assertCountEqual(binaries, [self.main, self.mpv])
        self.assertTrue(any(c[0] == '/usr/bin/otool' for c in self.commands))

    def test_rejects_missing_architecture_even_if_main_bundle_exists(self):
        self.architectures = 'x86_64'
        with self.assertRaisesRegex(ValueError, 'lacks arm64'):
            build.validate_app(self.app, 'arm64', '0.2.1', 1001)

    def test_rejects_mislabeled_and_invalid_architecture(self):
        with self.assertRaisesRegex(ValueError, 'arm64 or x64'):
            build.validate_app(self.app, 'universal', '0.2.1', 1001)

    def test_requires_identity_version_and_safe_executable_name(self):
        for update in [{'CFBundleIdentifier': 'wrong.id'},
                       {'CFBundleShortVersionString': '0.1.0'},
                       {'CFBundleVersion': '9'},
                       {'CFBundleExecutable': '../outside'}]:
            with self.subTest(update=update):
                self.write_info(**update)
                with self.assertRaises(ValueError):
                    build.validate_app(self.app, 'arm64', '0.2.1', 1001)
        self.write_info()

    def test_requires_flutter_assets_and_native_mpv(self):
        self.manifest.unlink()
        with self.assertRaisesRegex(ValueError, 'Flutter assets'):
            build.validate_app(self.app, 'arm64', '0.2.1', 1001)
        self.manifest.write_bytes(b'assets')
        self.mpv.write_bytes(b'not a Mach-O binary')
        with self.assertRaisesRegex(ValueError, 'bundled mpv'):
            build.validate_app(self.app, 'arm64', '0.2.1', 1001)

    def test_rejects_homebrew_and_build_machine_dynamic_library_dependencies(self):
        for dependency in ['/opt/homebrew/lib/libmpv.dylib',
                           '/usr/local/lib/libmpv.dylib',
                           '/Users/runner/build/libsomething.dylib']:
            with self.subTest(dependency=dependency):
                self.dependency = dependency
                with self.assertRaisesRegex(ValueError, 'Unbundled native dependency'):
                    build.validate_app(self.app, 'arm64', '0.2.1', 1001)

    def test_does_not_mutate_bundle_during_validation(self):
        before = {str(p): p.read_bytes() for p in self.app.rglob('*') if p.is_file()}
        build.validate_app(self.app, 'arm64', '0.2.1', 1001)
        after = {str(p): p.read_bytes() for p in self.app.rglob('*') if p.is_file()}
        self.assertEqual(before, after)

    def test_signs_inside_out_and_applies_entitlements_only_to_outer_app(self):
        entitlements = self.root / 'Release.entitlements'
        build.sign_adhoc(self.app, [self.main, self.mpv], entitlements)
        sign_commands = [c for c in self.commands if '--sign' in c]
        self.assertEqual(sign_commands[-1][-1], str(self.app))
        self.assertFalse(any(c[-1] == str(self.main) for c in sign_commands))
        framework = str(self.mpv.parent)
        self.assertLess(next(i for i, c in enumerate(sign_commands) if c[-1] == framework),
                        len(sign_commands) - 1)
        self.assertTrue(all(c[c.index('--sign') + 1] == '-' for c in sign_commands))
        self.assertEqual(len([c for c in sign_commands if '--entitlements' in c]), 1)
        self.assertEqual(self.commands[-1], ['/usr/bin/codesign', '--verify', '--deep',
                                           '--strict', str(self.app)])

    def test_shared_version_metadata_without_server_config(self):
        env = self.root / 'github-env'
        build.prepare_config('0.2.1', 1001, github_env=env)
        self.assertEqual(env.read_text(), 'APP_VERSION=0.2.1\nAPP_BUILD_NUMBER=1001\n')
        self.assertFalse((self.root / '.env').exists())
        with self.assertRaises(ValueError):
            build.prepare_config('invalid', 1001)

    def simulate_image_tools(self, arguments, **kwargs):
        arguments = [str(a) for a in arguments]
        if arguments[0] == '/usr/bin/ditto':
            shutil.copytree(arguments[1], arguments[2], symlinks=True)
        elif arguments[:2] == ['/usr/bin/hdiutil', 'create']:
            self.image_source = Path(arguments[arguments.index('-srcfolder') + 1])
            Path(arguments[-1]).write_bytes(b'dmg-image')
        elif arguments[:2] == ['/usr/bin/hdiutil', 'attach']:
            mount = Path(arguments[arguments.index('-mountpoint') + 1])
            shutil.copytree(self.image_source, mount, symlinks=True, dirs_exist_ok=True)
        return self.native(arguments, **kwargs)

    def test_package_copies_mounts_verifies_detaches_and_hashes_without_touching_source(self):
        with patch.object(build, 'run', side_effect=self.simulate_image_tools):
            dmg = build.package(self.app, 'arm64', '0.2.1', 1001, self.root / 'dist')
        self.assertEqual(dmg.name, 'music-macos-arm64-0.2.1.dmg')
        self.assertEqual(dmg.with_suffix('.dmg.sha256').read_text(),
            f'{hashlib.sha256(b"dmg-image").hexdigest()}  {dmg.name}\n')
        self.assertTrue(any(c[:2] == ['/usr/bin/hdiutil', 'detach'] for c in self.commands))
        self.assertFalse(self.image_source.exists())
        self.assertEqual(self.main.read_bytes(), b'\xcf\xfa\xed\xfe')
        self.assertFalse(any(str(self.app) == c[-1] for c in self.commands
                             if c[0] == '/usr/bin/codesign'))

    def test_mounted_image_is_detached_when_installed_signature_check_fails(self):
        def fail_installed_signature(arguments, **kwargs):
            values = [str(a) for a in arguments]
            if (values[0] == '/usr/bin/codesign' and '--verify' in values
                    and 'install-check' in values[-1]):
                raise subprocess.CalledProcessError(1, values)
            return self.simulate_image_tools(arguments, **kwargs)
        with patch.object(build, 'run', side_effect=fail_installed_signature):
            with self.assertRaises(subprocess.CalledProcessError):
                build.package(self.app, 'x64', '0.2.1', 1001, self.root / 'dist')
        self.assertTrue(any(c[:2] == ['/usr/bin/hdiutil', 'detach'] for c in self.commands))
        self.assertFalse((self.root / 'dist/music-macos-x64-0.2.1.dmg.sha256').exists())

    def test_external_framework_symlinks_are_rejected(self):
        outside = self.root / 'outside'
        outside.write_bytes(b'\xcf\xfa\xed\xfe')
        link = self.app / 'Contents/external'
        try:
            link.symlink_to(outside)
        except OSError:
            self.skipTest('Host does not permit creating symbolic links')
        with self.assertRaisesRegex(ValueError, 'external symbolic link'):
            build.validate_app(self.app, 'arm64', '0.2.1', 1001)


if __name__ == '__main__':
    unittest.main()
