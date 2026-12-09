#!/usr/bin/env python3
"""Install verified, stable-signed builds with same-volume replacement and rollback."""
import argparse
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from file_lock import file_lock
from signing import PROJECT, run, verify


def stop_installed():
    # Include diagnostic and other command-line launches of the installed binary.
    pattern = '^/Applications/Mori.app/Contents/MacOS/Mori([[:space:]]|$)'
    def pids():
        result = subprocess.run(['/usr/bin/pgrep', '-f', pattern], capture_output=True, text=True)
        if result.returncode not in (0, 1):
            raise RuntimeError('无法检查旧版进程，未替换应用。')
        return [int(pid) for pid in result.stdout.split()]
    for pid in pids():
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass  # Exited between listing and termination.
    deadline = time.monotonic() + 5
    while pids():
        if time.monotonic() >= deadline:
            raise RuntimeError('旧版尚未退出，未替换应用。')
        time.sleep(0.1)


def copy_bundle(source, destination):
    run('/usr/bin/ditto', source, destination)


def launch_installed(destination):
    run('/usr/bin/open', destination)


def install_bundle(source, destination, backup_root, *, migrate=False,
                   validate=verify, copy=copy_bundle, stop=stop_installed, launch=launch_installed):
    if source.is_symlink() or destination.is_symlink():
        raise RuntimeError('应用路径不能是符号链接。')
    requirement = validate(source)
    if destination.exists():
        try:
            old_requirement = validate(destination)
        except RuntimeError:
            old_requirement = None
        if old_requirement != requirement and not migrate:
            raise RuntimeError('签名身份发生变化，拒绝覆盖。仅首次迁移可使用 --migrate-signing；迁移后需重新授权。')
    destination.parent.mkdir(parents=True, exist_ok=True)
    backup_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.Mori-install-', dir=destination.parent) as temporary:
        stage = Path(temporary)
        staged = stage / 'Mori.app'
        previous = stage / 'previous.app'
        copy(source, staged)
        if validate(staged) != requirement:
            raise RuntimeError('暂存应用的签名身份发生变化，未替换旧版。')
        backup = None
        if destination.exists():
            backup = Path(tempfile.mkdtemp(prefix='Mori-', dir=backup_root)) / 'Mori.app'
            # Back up before stopping or moving the old app. A failed copy is harmless.
            copy(destination, backup)
        stop()
        if destination.exists():
            destination.rename(previous)
        try:
            staged.rename(destination)
            if validate(destination) != requirement:
                raise RuntimeError('安装后的签名身份与已验证版本不一致。')
            launch(destination)
        except Exception as failure:
            try:
                if destination.exists():
                    destination.rename(stage / 'failed.app')
                if previous.exists():
                    previous.rename(destination)
                    launch(destination)
            except Exception as rollback_error:
                raise RuntimeError(f'安装失败且回滚未完成；旧版备份：{backup}。{rollback_error}') from failure
            raise RuntimeError('安装失败，已恢复原安装状态：' + str(failure)) from failure
        return backup


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--migrate-signing', action='store_true', help='Explicit one-time transition from the old signer')
    options = parser.parse_args()
    destination = Path('/Applications/Mori.app')
    # Serialize both reading the build output and updates from other project clones.
    with file_lock(PROJECT / '.build/build.lock'), file_lock(Path.home() / 'Library/Application Support/Mori/install.lock'):
        backup = install_bundle(PROJECT / 'dist/Mori.app', destination, PROJECT / '.build/previous',
                                migrate=options.migrate_signing)
    print('已安装并启动：' + str(destination))
    if backup:
        print('可回退备份：' + str(backup))


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
