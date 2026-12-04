"""Version metadata shared by desktop release builders; never writes client config."""
from pathlib import Path
import re

CLIENT = Path(__file__).resolve().parents[1]


def validate_version(version, build_number):
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version):
        raise ValueError("Expected a stable semantic version, e.g. 0.2.1")
    if any(int(n) > 65535 for n in version.split('.')) or not 1 <= build_number <= 65535:
        raise ValueError("Desktop version components/build number must fit 16 bits")
    return version


def prepare_config(version, build_number, github_env=None):
    validate_version(version, build_number)
    if github_env:
        with Path(github_env).open('a', encoding='utf-8') as stream:
            stream.write(f'APP_VERSION={version}\nAPP_BUILD_NUMBER={build_number}\n')
