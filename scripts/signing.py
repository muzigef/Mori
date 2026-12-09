"""Shared signing checks. No ad-hoc or permissive designated requirements."""
import os
from pathlib import Path
import re
import plistlib
import subprocess

PROJECT = Path(__file__).resolve().parent.parent
SIGNING_ROOT = Path.home() / 'Library/Application Support/Mori/Signing'

def run(*args):
    result = subprocess.run([str(arg) for arg in args], capture_output=True, text=True)
    if result.returncode:
        # Arguments may contain the dedicated keychain password. Do not echo them.
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or '命令执行失败')
    return result.stdout + result.stderr

def configuration():
    identity = os.environ.get('MORI_SIGNING_IDENTITY', '').strip()
    keychain = os.environ.get('MORI_SIGNING_KEYCHAIN', '').strip()
    if not identity:
        for file in [SIGNING_ROOT / 'identity.sha1', PROJECT / '.build/signing-identity']:
            if file.exists():
                identity = file.read_text().strip()
                break
    if not re.fullmatch(r'[0-9A-Fa-f]{40}', identity):
        raise RuntimeError('需要固定证书的 SHA-1；禁止临时签名。运行 python3 scripts/setup-signing.py 配置本机身份。')
    own_identity = SIGNING_ROOT / 'identity.sha1'
    if not keychain and own_identity.exists() and own_identity.read_text().strip().upper() == identity.upper():
        keychain = str(SIGNING_ROOT / 'Mori.keychain-db')
        password_file = SIGNING_ROOT / 'keychain-password'
        if not Path(keychain).exists() or not password_file.exists():
            raise RuntimeError('固定签名钥匙串缺失，请恢复原签名备份；禁止重新生成身份。')
        run('/usr/bin/security', 'unlock-keychain', '-p', password_file.read_text(), keychain)
    return identity.upper(), keychain

def sign(app, identity, keychain):
    requirement = '=designated => identifier "local.Mori" and certificate leaf = H"' + identity + '"'
    args = ['/usr/bin/codesign', '--force', '--sign', identity, '--timestamp=none', '--requirements', requirement]
    if keychain:
        args += ['--keychain', keychain]
    run(*args, app)
    return verify(app)

def verify(app):
    app = Path(app)
    if app.is_symlink():
        raise RuntimeError('应用路径不能是符号链接。')
    metadata = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    executable = app / 'Contents/MacOS/Mori'
    if (metadata.get('CFBundleIdentifier') != 'local.Mori' or metadata.get('CFBundleExecutable') != 'Mori'
            or executable.is_symlink() or not executable.is_file() or not os.access(executable, os.X_OK)):
        raise RuntimeError('应用标识或可执行文件不符合 Mori 安装要求。')
    run('/usr/bin/codesign', '--verify', '--deep', '--strict', app)
    details = run('/usr/bin/codesign', '-d', '--verbose=4', '-r-', app)
    if 'Signature=adhoc' in details or 'flags=0x2(adhoc)' in details:
        raise RuntimeError('拒绝临时签名应用：每次重建会改变授权身份。')
    requirement = re.search(r'designated => (.+)', details)
    if not requirement or not re.fullmatch(r'identifier "?local\.Mori"? and certificate leaf = H"[0-9a-fA-F]{40}"', requirement[1]):
        raise RuntimeError('签名身份必须同时绑定 local.Mori 和固定证书，且不能绑定单次构建哈希。')
    # Verify that the signature actually satisfies its claimed designated requirement.
    run('/usr/bin/codesign', '--verify', '--strict', '-R', '=' + requirement[1], app)
    return requirement[1]
