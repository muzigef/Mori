#!/usr/bin/env python3
"""Create one persistent, local-only Mori code-signing identity. Never rotate it implicitly."""
import os
from pathlib import Path
import secrets
import shlex
import subprocess
import tempfile
from file_lock import file_lock

ROOT = Path.home() / 'Library/Application Support/Mori/Signing'
PROJECT = Path(__file__).resolve().parent.parent

def run(*args, **kwargs):
    return subprocess.run(args, check=True, capture_output=True, text=True, **kwargs)

def main():
    os.umask(0o077)
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    ROOT.chmod(0o700)
    identity_file = ROOT / 'identity.sha1'
    keychain = ROOT / 'Mori.keychain-db'
    password_file = ROOT / 'keychain-password'
    if identity_file.exists():
        if not keychain.exists() or not password_file.exists():
            raise RuntimeError('签名资料不完整，请恢复原有备份；不会自动创建新身份。')
        print('沿用已保存的 Mori 签名身份。')
    else:
        if keychain.exists() or password_file.exists():
            raise RuntimeError('存在未完成的签名配置，请检查后继续；不会覆盖密钥。')
        password = secrets.token_urlsafe(40)
        password_file.write_text(password)
        run('/usr/bin/security', 'create-keychain', '-p', password, str(keychain))
        run('/usr/bin/security', 'set-keychain-settings', '-lut', '21600', str(keychain))
        with tempfile.TemporaryDirectory(prefix='mori-signing-') as temporary:
            temp = Path(temporary)
            config = temp / 'openssl.cnf'
            config.write_text('''[req]
prompt = no
distinguished_name = dn
x509_extensions = extensions
[dn]
CN = Mori Local Code Signing
[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
''')
            run('/usr/bin/openssl', 'req', '-new', '-newkey', 'rsa:3072', '-nodes', '-x509',
                '-sha256', '-days', '3650', '-config', str(config),
                '-keyout', str(temp / 'key.pem'), '-out', str(ROOT / 'certificate.pem'))
            run('/usr/bin/openssl', 'pkcs12', '-export', '-name', 'Mori Local Code Signing',
                '-inkey', str(temp / 'key.pem'), '-in', str(ROOT / 'certificate.pem'),
                '-out', str(temp / 'identity.p12'), '-passout', 'stdin', input=password + '\n')
            run('/usr/bin/security', 'import', str(temp / 'identity.p12'), '-k', str(keychain),
                '-P', password, '-T', '/usr/bin/codesign')
            run('/usr/bin/security', 'set-key-partition-list', '-S', 'apple-tool:,apple:',
                '-s', '-k', password, str(keychain))
        fingerprint = run('/usr/bin/openssl', 'x509', '-in', str(ROOT / 'certificate.pem'),
                          '-noout', '-fingerprint', '-sha1').stdout.strip().split('=')[1].replace(':', '')
        identity_file.write_text(fingerprint + '\n')
        print('已创建并保存固定签名身份；私钥存储在 Mori 专用钥匙串。')
    run('/usr/bin/security', 'unlock-keychain', '-p', password_file.read_text(), str(keychain))
    check = run('/usr/bin/security', 'find-identity', '-p', 'codesigning', str(keychain)).stdout
    if 'CSSMERR_TP_NOT_TRUSTED' in check:
        print('请在 macOS 系统弹窗中授权本机代码签名证书；只设置信任用于代码签名。', flush=True)
        run('/usr/bin/security', 'add-trusted-cert', '-r', 'trustRoot', '-p', 'codeSign',
            '-k', str(keychain), str(ROOT / 'certificate.pem'))
    check = run('/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning', str(keychain)).stdout
    if identity_file.read_text().strip() not in check:
        raise RuntimeError('固定证书尚不可用，未更新构建配置。请完成系统的证书授权后重试。')
    search_list = shlex.split(run('/usr/bin/security', 'list-keychains', '-d', 'user').stdout)
    if str(keychain) not in search_list:
        run('/usr/bin/security', 'list-keychains', '-d', 'user', '-s', *search_list, str(keychain))
    (PROJECT / '.build').mkdir(exist_ok=True)
    (PROJECT / '.build/signing-identity').write_text(identity_file.read_text())
    print('签名配置：' + str(ROOT))

if __name__ == '__main__':
    try:
        with file_lock(ROOT / 'setup.lock'):
            main()
    except (RuntimeError, OSError) as error:
        raise SystemExit(str(error))
    except subprocess.CalledProcessError as error:
        # Never print command arguments, which may contain the temporary keychain password.
        raise SystemExit(error.stderr.strip() or '签名设置失败。')
