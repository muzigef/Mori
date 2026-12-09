#!/usr/bin/env python3
"""Exercise real signatures and failed-build preservation with disposable bundles."""
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'scripts'))
from signing import PROJECT, configuration, run, sign, verify

def bundle_hash(app):
    digest = hashlib.sha256()
    for path in sorted(app.rglob('*')):
        if path.is_file():
            digest.update(str(path.relative_to(app)).encode())
            digest.update(path.read_bytes())
    return digest.hexdigest()

def cdhash(app):
    return next(line for line in run('/usr/bin/codesign', '-d', '--verbose=4', app).splitlines() if line.startswith('CDHash='))

def main():
    identity, keychain = configuration()
    source = PROJECT / 'dist/Mori.app'
    original = verify(source)
    before = bundle_hash(source)
    with tempfile.TemporaryDirectory(prefix='mori-signing-test-', dir=PROJECT / '.build') as temporary:
        app = Path(temporary) / 'Mori.app'
        run('/usr/bin/ditto', source, app)
        old_hash = cdhash(app)
        plist_path = app / 'Contents/Info.plist'
        data = plistlib.loads(plist_path.read_bytes())
        data['CFBundleVersion'] = str(int(data['CFBundleVersion']) + 1)
        plist_path.write_bytes(plistlib.dumps(data))
        new_requirement = sign(app, identity, keychain)
        assert original == new_requirement
        assert cdhash(app) != old_hash
        # Validate the new build against the previously recorded requirement.
        run('/usr/bin/codesign', '--verify', '-R', '=' + original, app)
        print('PASS: changed build hash retains the same certificate-bound identity and satisfies the old requirement')
        fake_requirement = '=designated => identifier "local.Mori" and certificate leaf = H"' + '0' * 40 + '"'
        args = ['/usr/bin/codesign', '--force', '--sign', identity, '--timestamp=none', '--requirements', fake_requirement]
        if keychain:
            args += ['--keychain', keychain]
        run(*args, app)
        try:
            verify(app)
        except RuntimeError:
            pass
        else:
            raise AssertionError('Signature claiming a different certificate was accepted')
        print('PASS: claimed signing identity must match the actual signing certificate')
        run('/usr/bin/codesign', '--force', '--sign', '-', app)
        try:
            verify(app)
        except RuntimeError:
            pass
        else:
            raise AssertionError('Ad-hoc signature was accepted')
        print('PASS: ad-hoc builds are rejected before installation')
    for invalid in ['-', '0' * 40]:
        environment = dict(os.environ, MORI_SIGNING_IDENTITY=invalid)
        environment.pop('MORI_SIGNING_KEYCHAIN', None)
        result = subprocess.run(['bash', str(PROJECT / 'build.sh')], env=environment, capture_output=True)
        assert result.returncode != 0
        assert bundle_hash(source) == before
    print('PASS: absent or temporary signing identity aborts without altering the previous build')

if __name__ == '__main__':
    main()
