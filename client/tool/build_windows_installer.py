"""Prepare Windows CI config or package an existing Flutter x64 Release bundle.

No dependency resolution or Flutter build here. The workflow owns those steps.
A temporary staging copy keeps VC runtime files out of the build/source tree.
"""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import struct
import tempfile
from desktop_release_config import CLIENT, prepare_config, validate_version
RUNTIME_DLLS = ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")
REQUIRED_FILES = (
    "music_client.exe", "flutter_windows.dll", "libmpv-2.dll",
    "data/icudtl.dat", "data/app.so", "data/flutter_assets/AssetManifest.bin",
)


def check_x64_binary(path):
    with Path(path).open('rb') as stream:
        header = stream.read(64)
        if len(header) != 64 or header[:2] != b'MZ':
            raise ValueError(f'Invalid PE binary: {Path(path).name}')
        stream.seek(struct.unpack_from('<I', header, 60)[0])
        if stream.read(6) != b'PE\0\0\x64\x86':
            raise ValueError(f'Expected an x64 PE binary: {Path(path).name}')


def stage_bundle(bundle, runtime, destination):
    bundle, runtime, destination = map(Path, (bundle, runtime, destination))
    for relative in REQUIRED_FILES:
        if not (bundle / relative).is_file():
            raise ValueError(f"Incomplete Windows Release bundle: missing {relative}")
    if not list(bundle.glob("*_plugin.dll")):
        raise ValueError("Windows Release bundle contains no plugin DLLs")
    for name in RUNTIME_DLLS:
        if not (runtime / name).is_file():
            raise ValueError(f"Missing x64 Visual C++ runtime: {name}")
    if destination.exists():
        raise ValueError("Staging destination must not exist")
    # The build is trusted, but never package symlinks to files outside it.
    if any(path.is_symlink() for path in bundle.rglob("*")):
        raise ValueError("Release bundle must not contain symbolic links")
    for path in [bundle / 'music_client.exe', *bundle.glob('*.dll'),
                 *runtime.glob('*.dll')]:
        check_x64_binary(path)
    shutil.copytree(bundle, destination)
    for path in runtime.glob("*.dll"):
        shutil.copy2(path, destination / path.name)


def package(version, build_number, bundle, runtime, compiler, output):
    validate_version(version, build_number)
    compiler = Path(compiler).resolve()
    if not compiler.is_file():
        raise ValueError("Inno Setup compiler not found")
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="music-windows-installer-") as temp:
        stage = Path(temp) / "bundle"
        stage_bundle(bundle, runtime, stage)
        subprocess.run([
            str(compiler), f"/DAppVersion={version}", f"/DBuildNumber={build_number}",
            f"/DBundleDir={stage}", f"/DOutputDir={output}",
            str(CLIENT / "windows/installer/music_client.iss"),
        ], check=True)
    installer = output / f"music-windows-x64-{version}-setup.exe"
    if not installer.is_file() or installer.stat().st_size == 0:
        raise ValueError("Compiler did not produce the expected installer")
    with installer.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    installer.with_suffix(".exe.sha256").write_text(
        f"{digest}  {installer.name}\n", encoding="ascii",
    )
    return installer


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    prepare = sub.add_parser("prepare")
    prepare.add_argument("--version", required=True)
    prepare.add_argument("--build-number", required=True, type=int)
    pack = sub.add_parser("package")
    pack.add_argument("--version", required=True)
    pack.add_argument("--build-number", required=True, type=int)
    pack.add_argument("--bundle", type=Path,
                      default=CLIENT / "build/windows/x64/runner/Release")
    pack.add_argument("--runtime", type=Path, required=True)
    pack.add_argument("--compiler", type=Path, required=True)
    pack.add_argument("--output", type=Path, default=CLIENT.parent / "dist/windows")
    args = parser.parse_args()
    if args.command == "prepare":
        prepare_config(args.version, args.build_number,
                       github_env=os.environ.get("GITHUB_ENV"))
    else:
        print(package(args.version, args.build_number, args.bundle, args.runtime,
                      args.compiler, args.output))


if __name__ == "__main__":
    main()
