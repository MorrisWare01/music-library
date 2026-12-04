#!/usr/bin/env python3
"""Prepare/build an isolated HarmonyOS Flutter project without changing pubspec.lock."""
import argparse
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
from urllib.parse import urljoin, urlparse
from urllib.request import url2pathname

CLIENT = Path(__file__).resolve().parents[1]
PROJECT = CLIENT / "build" / "ohos-project"

# Pin forks: their default branches can be much older than our Flutter SDK.
PACKAGES_URL = "https://gitcode.com/openharmony-sig/flutter_packages.git"
PACKAGES_REF = "668b0fabed8f33d2c7e6afdccebdeec39de339fc"
MEDIA_URL = "https://gitcode.com/openharmony-sig/fluttertpc_media_kit.git"
MEDIA_REF = "862e795477d131d2e6f54311413291a83959c98b"
PLUS_URL = "https://gitcode.com/openharmony-sig/flutter_plus_plugins.git"
PLUS_REF = "cd11ce841e96848b2fa1a858b027978730987805"


def git_dependency(url, ref, path):
    return {"git": {"url": url, "ref": ref, "path": path}}


def dependency_overrides():
    overrides = {}
    for package in ("file_selector", "path_provider", "shared_preferences", "url_launcher"):
        for name in (package, package + "_ohos"):
            overrides[name] = git_dependency(
                PACKAGES_URL, PACKAGES_REF, f"packages/{package}/{name}"
            )
    overrides["package_info_plus"] = git_dependency(
        PLUS_URL, PLUS_REF, "packages/package_info_plus/package_info_plus"
    )
    overrides["media_kit"] = git_dependency(MEDIA_URL, MEDIA_REF, "media_kit")
    overrides["media_kit_libs_audio"] = git_dependency(
        MEDIA_URL, MEDIA_REF, "libs/universal/media_kit_libs_audio"
    )
    # The fork's umbrella package references versions not all published on Pub.
    # Keep its entire native-library family at the same revision.
    for platform in ("android", "ios", "macos", "windows", "ohos", "linux"):
        name = "media_kit_libs_linux" if platform == "linux" else f"media_kit_libs_{platform}_audio"
        overrides[name] = git_dependency(MEDIA_URL, MEDIA_REF, f"libs/{platform}/{name}")
    # Cover transitive UI imports too (flutter_riverpod imports material_ui).
    # The pinned OH SDK has these widgets adapted for TargetPlatform.ohos.
    for package in ("material_ui", "cupertino_ui"):
        overrides[package] = {"path": f"ohos/compat/{package}"}
    return {"dependency_overrides": overrides}


def prepare(signing_profile=None, signing_config=None):
    # Refresh only source inputs, retaining the isolated Pub cache/lock/build output.
    # Never copy client/build recursively or write to the normal client's manifests.
    PROJECT.mkdir(parents=True, exist_ok=True)
    for name in ("lib", "assets", "ohos"):
        destination = PROJECT / name
        if destination.exists():
            shutil.rmtree(destination)
        shutil.copytree(
            CLIENT / name, destination,
            ignore=shutil.ignore_patterns(
                "oh_modules", "node_modules", "build", ".hvigor", ".idea",
                "local.properties", ".sign", "material", "*.local.json5",
                "*.p12", "*.cer", "*.p7b", "*.csr",
            ),
        )
    shutil.copy2(CLIENT / "pubspec.yaml", PROJECT / "pubspec.yaml")
    # JSON is valid YAML; avoid a Python YAML dependency in the build tool.
    (PROJECT / "pubspec_overrides.yaml").write_text(
        json.dumps(dependency_overrides(), indent=2) + "\n", encoding="utf-8"
    )
    # Remove legacy config from previously prepared projects. The assets tree
    # was refreshed above, so an old assets/server.env is removed as well.
    (PROJECT / ".env").unlink(missing_ok=True)
    if signing_profile is not None:
        destination = PROJECT / "ohos" / "build-profile.json5"
        shutil.copy2(signing_profile, destination)
        destination.chmod(0o600)
    if signing_config is not None:
        destination = PROJECT / "ohos" / ".sign" / "sign-config.json5"
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(signing_config, destination)
        destination.chmod(0o600)
    return PROJECT


def verify_native_libraries():
    config_path = PROJECT / ".dart_tool" / "package_config.json"
    config = json.loads(config_path.read_text(encoding="utf-8"))
    package = next(p for p in config["packages"] if p["name"] == "media_kit_libs_ohos_audio")
    root_uri = urljoin(config_path.as_uri(), package["rootUri"])
    root = Path(url2pathname(urlparse(root_uri).path))
    for name in ("libmpv.so.2", "libc++_shared.so"):
        library = root / "ohos" / "libs" / "arm64-v8a" / name
        if not library.is_file():
            raise ValueError(
                f"Missing native library: {library}. Install git-lfs, authenticate to "
                "GitCode and run git lfs pull in the cached media_kit repository."
            )
        with library.open("rb") as source:
            if source.read(4) != b"\x7fELF":
                raise ValueError(
                    f"{library} is not an ELF library (possibly a Git LFS pointer). "
                    "Install git-lfs and authenticate to GitCode, then run git lfs pull "
                    "in the cached media_kit repository. Do not build with LFS pointer files."
                )


def run(command):
    subprocess.run(command, cwd=PROJECT, check=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter", default=os.environ.get("OHOS_FLUTTER"),
                        help="HarmonyOS Flutter executable (or set OHOS_FLUTTER)")
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--debug", action="store_true", help="Build debug instead of release")
    parser.add_argument("--build-name")
    parser.add_argument("--build-number", type=int)
    signing = parser.add_mutually_exclusive_group()
    signing.add_argument("--signing-profile", type=Path,
                         help="Local DevEco build-profile.json5 with signing config and absolute paths")
    signing.add_argument("--signing-config", type=Path,
                         help="DevEco .sign/sign-config.json5 with absolute certificate/profile paths")
    parser.add_argument("--repository", help="GitHub owner/repository for update checks")
    args = parser.parse_args(argv)
    if args.build_number is not None and not 0 < args.build_number <= 2147483647:
        parser.error("--build-number must be in 1..2147483647")
    if not args.prepare_only and not args.flutter:
        parser.error("Use --flutter /path/to/ohos-flutter/bin/flutter or set OHOS_FLUTTER")
    if args.signing_profile and not args.signing_profile.is_file():
        parser.error("--signing-profile must point to an existing file")
    if args.signing_config and not args.signing_config.is_file():
        parser.error("--signing-config must point to an existing file")
    if not args.prepare_only:
        # Fail clearly before attempting dependency resolution with stock Flutter.
        executable = shutil.which(args.flutter)
        if executable is None:
            parser.error(f"Flutter executable not found: {args.flutter}")
        args.flutter = str(Path(executable).resolve())
        help_result = subprocess.run(
            [args.flutter, "build", "--help"], capture_output=True, text=True
        )
        if help_result.returncode != 0 or not re.search(r"^\s+hap\s", help_result.stdout, re.MULTILINE):
            parser.error("This Flutter SDK does not support 'build hap'; use the HarmonyOS fork")
    project = prepare(signing_profile=args.signing_profile, signing_config=args.signing_config)
    print(f"HarmonyOS project: {project}", flush=True)
    if args.prepare_only:
        return 0
    run([args.flutter, "pub", "get"])
    verify_native_libraries()
    command = [args.flutter, "build", "hap", "--debug" if args.debug else "--release",
               "--target-platform=ohos-arm64"]
    if args.signing_profile is None and args.signing_config is None:
        command.append("--no-codesign")
    if args.build_name:
        command.append(f"--build-name={args.build_name}")
    if args.build_number is not None:
        command.append(f"--build-number={args.build_number}")
    if args.repository:
        command.append(f"--dart-define=UPDATE_GITHUB_REPOSITORY={args.repository}")
    run(command)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"HarmonyOS build failed: {error}", file=sys.stderr)
        sys.exit(1)
