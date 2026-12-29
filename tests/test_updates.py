"""Offline request, staging and import tests. See docs/mirror-portal-update.md."""
import hashlib
import io
import json
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import dependency_bundle as bundle
import updates


class UpdatesTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        mock = patch.multiple(updates, STATE=self.base / 'state', NPM=self.base / 'npm',
                              PYPI=self.base / 'python')
        mock.start()
        self.addCleanup(mock.stop)
        # Avoid changing the test process umask.
        updates.initialize()
        self.db = updates.connect()
        self.addCleanup(self.db.close)
        self.item = dict(kind='python', name='demo_lib', version='1.2', reason='internal only')
        with self.db:
            self.req = updates.submit(self.db, self.item)

    def export(self):
        with self.db:
            return updates.export(self.db, [self.req['id']])

    @staticmethod
    def package(batch, filename='python/demo_lib-1.2-py3-none-any.whl'):
        whl = io.BytesIO()
        with zipfile.ZipFile(whl, 'w') as file:
            file.writestr('demo_lib-1.2.dist-info/METADATA', 'Name: demo-lib\nVersion: 1.2\n')
        data = io.BytesIO()
        with tarfile.open(mode='w:gz', fileobj=data) as archive:
            for name, value in [('requests.json', json.dumps(batch).encode()), (filename, whl.getvalue())]:
                info = tarfile.TarInfo(name)
                info.size = len(value)
                archive.addfile(info, io.BytesIO(value))
        return data.getvalue()

    def inspect(self, data, checksum=None):
        return updates.import_action(self.db, io.BytesIO(data), len(data),
                                     checksum or hashlib.sha256(data).hexdigest(), False)

    def apply(self, result):
        return updates.import_action(self.db, None, 0, result['checksum'], True)

    def test_merge_and_export(self):
        with self.db:
            result = updates.submit(self.db, dict(self.item, name='Demo-Lib'))
        self.assertTrue(result['merged'])
        self.assertEqual(2, updates.dashboard(self.db)['requests'][0]['votes'])
        batch = self.export()
        self.assertEqual(batch['items'], [dict(kind='python', name='demo-lib', version='1.2')])
        self.assertNotIn('internal only', json.dumps(batch))

    def test_name_and_version_validation(self):
        for name in ['--flag', 'http://other', 'local/path', '@org/', 'my pkg', 'htpasswd']:
            with self.assertRaises(bundle.Invalid):
                bundle.spec(dict(kind='npm', name=name))
        self.assertEqual('@a/x', bundle.spec(dict(kind='npm', name='@a/x'))['name'])
        with self.assertRaises(bundle.Invalid):
            bundle.spec(dict(self.item, version='>=1.0'))

    def test_preview_and_idempotence(self):
        data = self.package(self.export())
        result = self.inspect(data)
        self.assertFalse(updates.PYPI.exists())
        self.assertEqual(self.apply(result)['added'], 1)
        self.assertEqual(len(list(updates.PYPI.iterdir())), 1)
        self.assertEqual(updates.dashboard(self.db)['requests'], [])
        with self.assertRaises(bundle.Invalid):
            self.inspect(data)

    def test_reject_wrong_digest_or_changed_manifest(self):
        batch = self.export()
        with self.assertRaises(bundle.Invalid):
            self.inspect(self.package(batch), '0' * 64)
        batch['items'][0]['version'] = '2.0'
        with self.assertRaises(bundle.Invalid):
            self.inspect(self.package(batch))
        self.assertFalse(updates.PYPI.exists())

    def test_withdraw_invalidates_preview(self):
        batch = self.export()
        result = self.inspect(self.package(batch))
        with self.db:
            updates.withdraw(self.db, batch['batch'])
        with self.assertRaises(bundle.Invalid):
            self.apply(result)
        self.assertNotEqual(self.export()['batch'], batch['batch'])

    def test_unexpected_files_and_missing_requested_package(self):
        batch = self.export()
        for name in ('python/other-1.0-py3-none-any.whl', 'npm/htpasswd', '../outside', '/x'):
            with self.assertRaises(bundle.Invalid):
                self.inspect(self.package(batch, name))
        self.assertFalse(updates.PYPI.exists())

    def test_different_content_does_not_replace_file(self):
        filename = 'demo_lib-1.2-py3-none-any.whl'
        updates.PYPI.mkdir()
        target = updates.PYPI / filename
        target.write_bytes(b'old')
        with self.assertRaises(bundle.Invalid):
            self.inspect(self.package(self.export()))
        self.assertEqual(target.read_bytes(), b'old')


if __name__ == '__main__':
    unittest.main()
