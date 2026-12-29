#!/usr/bin/env python3
"""Build a local Android APK and its SHA-256 file using the Flutter toolchain."""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess

SCRIPT_DIR = Path(__file__).resolve().parent


def _pubspec_release_tag() -> str:
    pubspec = (SCRIPT_DIR / 'pubspec.yaml').read_text(encoding='utf-8')
    return 'v' + re.search(r'^version:\s*([^\s+]+)', pubspec, re.MULTILINE)[1]


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def _resolve_toolchain_env() -> tuple[str, dict[str, str]]:
    env = dict(os.environ)
    flutter_bin = shutil.which('flutter')
    if not flutter_bin and env.get('FLUTTER_ROOT'):
        folder = Path(env['FLUTTER_ROOT']) / 'bin'
        env['PATH'] = os.pathsep.join([str(folder), env.get('PATH', '')])
        flutter_bin = shutil.which('flutter', path=env['PATH'])
    if not flutter_bin:
        raise RuntimeError('Install Flutter and add its bin directory to PATH or set FLUTTER_ROOT.')
    return flutter_bin, env


def build_apk(
    *,
    out_dir: Path,
    version: str,
    default_lang: str,
    skip_tests: bool,
    build_dir: Path | None,
) -> dict[str, Path]:
    flutter_bin, env = _resolve_toolchain_env()
    out_dir.mkdir(parents=True, exist_ok=True)
    ver_clean = version.lstrip('v')

    # Optionally redirect ./build to tmpfs/scratch to avoid filling /home
    build_link = SCRIPT_DIR / 'build'
    created_link = False
    if build_dir is not None:
        build_dir.mkdir(parents=True, exist_ok=True)
        if build_link.is_symlink():
            build_link.unlink()
        elif build_link.exists():
            shutil.rmtree(build_link)
        build_link.symlink_to(build_dir)
        created_link = True

    try:
        subprocess.run([flutter_bin, 'pub', 'get'], cwd=str(SCRIPT_DIR), env=env, check=True)
        if not skip_tests:
            subprocess.run([flutter_bin, 'test'], cwd=str(SCRIPT_DIR), env=env, check=True)

        subprocess.run(
            [
                flutter_bin, 'build', 'apk', '--release',
                f'--dart-define=APP_DEFAULT_LANGUAGE={default_lang}',
                f'--build-name={ver_clean}',
            ],
            cwd=str(SCRIPT_DIR),
            env=env,
            check=True,
        )

        built_apk = SCRIPT_DIR / 'build' / 'app' / 'outputs' / 'flutter-apk' / 'app-release.apk'
        if not built_apk.is_file():
            raise FileNotFoundError(f'Built APK not found: {built_apk}')

        apk_name = f'Collector_Android_Controller_v{ver_clean}-{default_lang}.apk'
        apk_dest = out_dir / apk_name
        shutil.copy2(built_apk, apk_dest)
        sha_dest = out_dir / f'{apk_name}.sha256'
        sha_dest.write_text(f'{_sha256(apk_dest)}  {apk_name}\n', encoding='utf-8')
        return {'apk': apk_dest, 'apk_sha': sha_dest}
    finally:
        if created_link and build_link.is_symlink():
            build_link.unlink()


def main() -> int:
    parser = argparse.ArgumentParser(description='Build Collector Android Controller release APK')
    parser.add_argument('--version', default=_pubspec_release_tag(), help='Release version/tag (defaults to pubspec.yaml)')
    parser.add_argument('--lang', choices=('zh', 'en'), default='zh', help='Default first-launch language')
    parser.add_argument('--out-dir', type=Path, default=SCRIPT_DIR / 'dist', help='Output directory for APK')
    parser.add_argument('--build-dir', type=Path, default=None, help='Optional scratch build directory (e.g. /dev/shm/android_build)')
    parser.add_argument('--skip-tests', action='store_true', help='Skip flutter test before APK build')
    args = parser.parse_args()

    artifacts = build_apk(
        out_dir=args.out_dir.resolve(),
        version=args.version,
        default_lang=args.lang,
        skip_tests=args.skip_tests,
        build_dir=args.build_dir,
    )
    for k, p in artifacts.items():
        print(f'[BUILT] {k:8s}: {p} ({p.stat().st_size / 1024 / 1024:.2f} MiB)', flush=True)

    return 0


if __name__ == '__main__':
    raise SystemExit(main())
