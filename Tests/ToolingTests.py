#!/usr/bin/env python3
"""Failure-path tests use disposable directories, never /Applications or real keys."""
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'scripts'))
from build import replace_output
from file_lock import file_lock
from install import install_bundle


class ToolingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.source = self.root / 'source.app'
        self.destination = self.root / 'Applications/Mori.app'
        self.backups = self.root / 'backups'
        for app, version in [(self.source, 'new'), (self.destination, 'old')]:
            app.mkdir(parents=True)
            (app / 'version').write_text(version)
        self.stopped = False
        self.launched = []

    def stop(self):
        self.stopped = True

    def launch(self, app):
        self.launched.append((app / 'version').read_text())

    def install(self, **overrides):
        options = dict(validate=lambda app: 'fixed identity', copy=shutil.copytree,
                       stop=self.stop, launch=self.launch)
        options.update(overrides)
        return install_bundle(self.source, self.destination, self.backups, **options)

    def test_success_and_backup(self):
        backup = self.install()
        self.assertTrue(self.stopped)
        self.assertEqual((self.destination / 'version').read_text(), 'new')
        self.assertEqual((backup / 'version').read_text(), 'old')
        self.assertEqual(self.launched, ['new'])

    def test_wrong_signer_rejected_before_stopping(self):
        with self.assertRaisesRegex(RuntimeError, '签名身份发生变化'):
            self.install(validate=lambda app: 'old signer' if app == self.destination else 'new signer')
        self.assertFalse(self.stopped)
        self.assertEqual((self.destination / 'version').read_text(), 'old')

    def test_staging_failure_preserves_running_installation(self):
        def validate(app):
            if app not in (self.source, self.destination):
                raise RuntimeError('corrupt staging copy')
            return 'fixed identity'
        with self.assertRaisesRegex(RuntimeError, 'corrupt staging'):
            self.install(validate=validate)
        self.assertFalse(self.stopped)
        self.assertEqual((self.destination / 'version').read_text(), 'old')

    def test_backup_failure_does_not_stop_or_replace(self):
        def copy(source, destination):
            if source == self.destination:
                raise OSError('backup volume unavailable')
            shutil.copytree(source, destination)
        with self.assertRaises(OSError):
            self.install(copy=copy)
        self.assertFalse(self.stopped)
        self.assertEqual((self.destination / 'version').read_text(), 'old')

    def test_postinstall_validation_failure_restores_and_relaunches(self):
        def validate(app):
            if app == self.destination and (app / 'version').read_text() == 'new':
                raise RuntimeError('post-install failure')
            return 'fixed identity'
        with self.assertRaisesRegex(RuntimeError, '已恢复'):
            self.install(validate=validate)
        self.assertEqual((self.destination / 'version').read_text(), 'old')
        self.assertEqual(self.launched, ['old'])
        self.assertEqual(len(list(self.backups.glob('*/Mori.app/version'))), 1)

    def test_launch_failure_rolls_back(self):
        def launch(app):
            self.launch(app)
            if (app / 'version').read_text() == 'new':
                raise RuntimeError('launch failed')
        with self.assertRaisesRegex(RuntimeError, '已恢复'):
            self.install(launch=launch)
        self.assertEqual((self.destination / 'version').read_text(), 'old')
        self.assertEqual(self.launched, ['new', 'old'])

    def test_first_install_failure_leaves_no_broken_application(self):
        shutil.rmtree(self.destination)
        with self.assertRaisesRegex(RuntimeError, '已恢复'):
            self.install(launch=lambda _: (_ for _ in ()).throw(RuntimeError('cannot launch')))
        self.assertFalse(self.destination.exists())

    def test_build_publish_failure_restores_old_build(self):
        original = Path.rename
        def rename(path, target):
            if path == self.source:
                raise OSError('publish failed')
            return original(path, target)
        with patch.object(Path, 'rename', rename), self.assertRaises(OSError):
            replace_output(self.source, self.destination)
        self.assertEqual((self.destination / 'version').read_text(), 'old')
        self.assertTrue(self.source.exists())

    def test_failed_build_rollback_keeps_recoverable_copy(self):
        original = Path.rename
        def rename(path, target):
            if path != self.destination:
                raise OSError('rename failed')
            return original(path, target)
        with patch.object(Path, 'rename', rename), self.assertRaisesRegex(RuntimeError, '旧版保存在'):
            replace_output(self.source, self.destination)
        backups = list(self.destination.parent.glob('.mori-rollback-*/Mori.app/version'))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), 'old')

    def test_locks_reject_concurrency_and_release_after_error(self):
        path = self.root / 'operation.lock'
        with self.assertRaises(ValueError):
            with file_lock(path):
                with self.assertRaises(RuntimeError):
                    with file_lock(path):
                        self.fail('concurrent operation acquired lock')
                raise ValueError('operation failed')
        with file_lock(path):
            pass

    def test_locks_reject_symlinks(self):
        target = self.root / 'untouched'
        target.write_text('keep')
        link = self.root / 'operation.lock'
        link.symlink_to(target)
        with self.assertRaises(OSError):
            with file_lock(link):
                self.fail('symlink lock accepted')
        self.assertEqual(target.read_text(), 'keep')


if __name__ == '__main__':
    unittest.main()
