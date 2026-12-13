import argparse
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

from app_build import app

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--abi', action='append', choices=['arm64-v8a', 'armeabi-v7a', 'x86_64'])
parser.add_argument('--variant', choices=['all', 'full', 'no-repo'], default='all')
options = parser.parse_args()
env = os.environ.copy()
if platform.system() == 'Darwin':
    env['LANG'] = 'en_US.UTF-8'
    env['LC_ALL'] = 'en_US.UTF-8'
env.setdefault('GOPROXY', 'https://goproxy.cn,direct')
env.setdefault('GOSUMDB', 'off')
flutter = shutil.which('flutter')
if not flutter:
    raise SystemExit('请先将 Flutter SDK 的 bin 目录加入 PATH。')
abi_args = [item for abi in options.abi or [] for item in ['--abi', abi]]
variants = ['no-repo', 'full'] if options.variant == 'all' else [options.variant]
subprocess.run([flutter, 'pub', 'get'], cwd=root, env=env, check=True)
for variant in variants:
    variant_env = env.copy()
    if variant == 'no-repo':
        variant_env['DISABLE_ONLINE_MODULE_REPO'] = 'true'
    else:
        variant_env.pop('DISABLE_ONLINE_MODULE_REPO', None)
    print(f'=== 构建 Android 变体：{variant} ===', flush=True)
    subprocess.run(
        [sys.executable, str(root / 'scripts' / 'build_native.py'), '--platform', 'android', *abi_args],
        cwd=root,
        env=variant_env,
        check=True,
    )
    build_args = [
        flutter,
        'build',
        'apk',
        '--release',
        '--split-per-abi',
        '--no-pub',
        *app.flutter_arguments_for(variant_env),
    ]
    if options.abi:
        targets = {'arm64-v8a': 'android-arm64', 'armeabi-v7a': 'android-arm', 'x86_64': 'android-x64'}
        build_args += ['--target-platform', ','.join(targets[abi] for abi in options.abi)]
    subprocess.run(build_args, cwd=root, env=variant_env, check=True)
    subprocess.run(
        [sys.executable, str(root / 'scripts' / 'package_release.py'), '--platform', 'android', *abi_args],
        cwd=root,
        env=variant_env,
        check=True,
    )
