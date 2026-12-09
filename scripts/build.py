#!/usr/bin/env python3
import platform
from pathlib import Path
import shutil
import sys
import tempfile
from file_lock import file_lock
from signing import PROJECT, configuration, run, sign

def replace_output(staged, destination):
    # Keep the rollback copy outside the build's temporary directory. If restoring
    # fails, temporary-directory cleanup must not destroy the only previous build.
    rollback = None
    if destination.exists():
        rollback = Path(tempfile.mkdtemp(prefix='.mori-rollback-', dir=destination.parent))
        destination.rename(rollback / 'Mori.app')
    try:
        staged.rename(destination)
    except BaseException as failure:
        if rollback:
            try:
                (rollback / 'Mori.app').rename(destination)
            except OSError as error:
                raise RuntimeError(f'构建替换失败，旧版保存在 {rollback / "Mori.app"}：{error}') from failure
            rollback.rmdir()
        raise
    if rollback:
        shutil.rmtree(rollback, ignore_errors=True)

def main():
    identity, keychain = configuration()
    dist = PROJECT / 'dist'
    dist.mkdir(exist_ok=True)
    # Build and sign away from the existing runnable bundle. Failures leave it intact.
    with tempfile.TemporaryDirectory(prefix='.mori-build-', dir=dist) as temporary:
        stage = Path(temporary)
        app = stage / 'Mori.app'
        (app / 'Contents/MacOS').mkdir(parents=True)
        (app / 'Contents/Resources').mkdir()
        shutil.copy2(PROJECT / 'Info.plist', app / 'Contents/Info.plist')
        shutil.copy2(PROJECT / 'Assets/Mori.icns', app / 'Contents/Resources/Mori.icns')
        # Fail early for a missing certificate, private key, or trust setup.
        shutil.copyfile('/usr/bin/true', app / 'Contents/MacOS/Mori')
        (app / 'Contents/MacOS/Mori').chmod(0o755)
        sign(app, identity, keychain)
        run('/usr/bin/xcrun', 'swiftc', '-swift-version', '6', '-O',
            '-warnings-as-errors', '-target', platform.machine() + '-apple-macosx14.0',
            *sorted((PROJECT / 'Sources').glob('*.swift')),
            '-framework', 'AppKit', '-framework', 'Carbon', '-framework', 'ScreenCaptureKit',
            '-framework', 'Vision', '-framework', 'Security', '-o', app / 'Contents/MacOS/Mori')
        requirement = sign(app, identity, keychain)
        run('/usr/bin/plutil', '-lint', app / 'Contents/Info.plist')
        destination = dist / 'Mori.app'
        replace_output(app, destination)
        print('已构建并验证固定签名：' + str(destination))
        print('授权身份：' + requirement)

if __name__ == '__main__':
    try:
        with file_lock(PROJECT / '.build/build.lock'):
            main()
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
