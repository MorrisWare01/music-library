"""Validate and package a complete macOS Flutter .app as an ad-hoc signed DMG.

No Developer ID certificate, Apple account, notarization or Gatekeeper bypass.
All native tools run on macOS only; validation is unit-testable on other hosts.
"""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

from desktop_release_config import CLIENT, prepare_config, validate_version

MACHO_MAGIC = {
    b'\xfe\xed\xfa\xce', b'\xce\xfa\xed\xfe',
    b'\xfe\xed\xfa\xcf', b'\xcf\xfa\xed\xfe',
    b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca',
    b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca',
}


def run(arguments, **kwargs):
    return subprocess.run([str(a) for a in arguments], check=True, **kwargs)


def validate_app(app, arch, version, build_number):
    validate_version(version, build_number)
    if arch not in ('arm64', 'x64'):
        raise ValueError('Expected macOS arm64 or x64')
    app = Path(app).resolve()
    if app.suffix != '.app' or not app.is_dir():
        raise ValueError('Expected a complete .app directory')
    with (app / 'Contents/Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    if (info.get('CFBundleIdentifier') != 'com.morrisware.music'
            or info.get('CFBundleShortVersionString') != version
            or str(info.get('CFBundleVersion')) != str(build_number)):
        raise ValueError('Application identity/version does not match release')
    executable = info.get('CFBundleExecutable')
    if not isinstance(executable, str) or not executable or Path(executable).name != executable:
        raise ValueError('Invalid CFBundleExecutable')
    main = app / 'Contents/MacOS' / executable
    if not main.is_file():
        raise ValueError('Missing application executable')
    manifest = app / 'Contents/Frameworks/App.framework/Resources/flutter_assets/AssetManifest.bin'
    if not manifest.is_file():
        raise ValueError('Missing Flutter assets')
    binaries = []
    for path in app.rglob('*'):
        if path.is_symlink():
            # Preserve framework symlinks, but never ship links outside the app.
            if not path.resolve().is_relative_to(app):
                raise ValueError('Application contains an external symbolic link')
            continue
        if path.is_file():
            with path.open('rb') as stream:
                if stream.read(4) in MACHO_MAGIC:
                    binaries.append(path)
    if main not in binaries or not any('mpv' in str(p.relative_to(app)).lower() for p in binaries):
        raise ValueError('Missing Mach-O executable or bundled mpv')
    required = 'x86_64' if arch == 'x64' else 'arm64'
    for binary in binaries:
        architectures = run(['/usr/bin/lipo', '-archs', binary],
                            capture_output=True, text=True).stdout.split()
        if required not in architectures:
            raise ValueError(f'Native binary lacks {required}: {binary.relative_to(app)}')
        dependencies = run(['/usr/bin/otool', '-L', binary],
                           capture_output=True, text=True).stdout.splitlines()
        for line in dependencies:
            if not line[:1].isspace():
                continue
            dependency = line.strip().split(' (', 1)[0]
            if not dependency.startswith(('@rpath/', '@loader_path/', '@executable_path/',
                                           '/System/Library/', '/usr/lib/')):
                raise ValueError(f'Unbundled native dependency: {dependency}')
    return binaries


def sign_adhoc(app, binaries, entitlements):
    # Sign native code inside-out. Do not apply the app's sandbox entitlements
    # to frameworks, and do not modify the source build's signatures.
    # Signing Contents/MacOS/<executable> makes codesign validate the enclosing
    # app, even when given the executable path. Defer it until all frameworks
    # are signed; signing the outer bundle signs its main executable as well.
    with (app / 'Contents/Info.plist').open('rb') as stream:
        executable = plistlib.load(stream)['CFBundleExecutable']
    main = app / 'Contents/MacOS' / executable
    for binary in sorted(binaries, key=lambda p: len(p.parts), reverse=True):
        if binary == main:
            continue
        run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', binary])
    bundles = sorted((p for p in app.rglob('*')
                      if not p.is_symlink() and p.suffix in ('.framework', '.app', '.xpc')),
                     key=lambda p: len(p.parts), reverse=True)
    for bundle in bundles:
        run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', bundle])
    run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none',
         '--entitlements', entitlements, app])
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', app])


def package(app, arch, version, build_number, output,
            entitlements=CLIENT / 'macos/Runner/Release.entitlements'):
    validate_version(version, build_number)
    app = Path(app).resolve()
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    dmg = output / f'music-macos-{arch}-{version}.dmg'
    with tempfile.TemporaryDirectory(prefix='music-macos-dmg-') as temp:
        root = Path(temp)
        stage = root / 'image'
        stage.mkdir()
        copied = stage / app.name
        run(['/usr/bin/ditto', app, copied])
        binaries = validate_app(copied, arch, version, build_number)
        sign_adhoc(copied, binaries, entitlements)
        (stage / 'Applications').symlink_to('/Applications', target_is_directory=True)
        (stage / 'README.txt').write_text(
            'Music Library\n\nDrag the app to Applications.\n'
            'This test build is ad-hoc signed, NOT Developer ID signed or notarized.\n'
            'macOS Gatekeeper may block it. Follow your system security policy;\n'
            'this image does not disable Gatekeeper or remove quarantine.\n', encoding='utf-8')
        run(['/usr/bin/hdiutil', 'create', '-volname', 'Music Library',
             '-srcfolder', stage, '-format', 'UDZO', '-ov', dmg])
        run(['/usr/bin/hdiutil', 'verify', dmg])
        mount = root / 'mounted'
        mount.mkdir()
        attached = False
        try:
            run(['/usr/bin/hdiutil', 'attach', dmg, '-readonly', '-nobrowse',
                 '-mountpoint', mount])
            attached = True
            # Simulate dragging to Applications, but only inside temporary CI
            # storage. Never install/start the app in the runner user's account.
            installed = root / 'install-check' / app.name
            installed.parent.mkdir()
            run(['/usr/bin/ditto', mount / app.name, installed])
            validate_app(installed, arch, version, build_number)
            run(['/usr/bin/codesign', '--verify', '--deep', '--strict', installed])
            if not (mount / 'Applications').is_symlink():
                raise ValueError('DMG is missing the Applications shortcut')
        finally:
            if attached:
                run(['/usr/bin/hdiutil', 'detach', mount])
    with dmg.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    dmg.with_suffix('.dmg.sha256').write_text(f'{digest}  {dmg.name}\n', encoding='ascii')
    return dmg


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    prepare = sub.add_parser('prepare')
    prepare.add_argument('--version', required=True)
    prepare.add_argument('--build-number', type=int, required=True)
    pack = sub.add_parser('package')
    pack.add_argument('--app', type=Path, required=True)
    pack.add_argument('--arch', choices=['arm64', 'x64'], required=True)
    pack.add_argument('--version', required=True)
    pack.add_argument('--build-number', type=int, required=True)
    pack.add_argument('--output', type=Path, default=CLIENT.parent / 'dist/macos')
    args = parser.parse_args()
    if args.command == 'prepare':
        prepare_config(args.version, args.build_number,
                       github_env=os.environ.get('GITHUB_ENV'))
    else:
        print(package(args.app, args.arch, args.version, args.build_number, args.output))


if __name__ == '__main__':
    main()
