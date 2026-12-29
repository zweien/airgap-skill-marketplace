"""Offline upgrade regression tests, with synthetic stores only."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

source = Path(__file__).resolve().parents[1] / 'online/combined-update.py'
spec = importlib.util.spec_from_file_location('combined', source)
up = importlib.util.module_from_spec(spec)
spec.loader.exec_module(up)


class CombinedTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(temp.name)
        Path('backups').mkdir()
        up.PYPI.mkdir(parents=True)
        self.pkg = up.NPM / 'lib'
        self.pkg.mkdir(parents=True)
        self.db = up.NPM / '.verdaccio-db.json'
        self.db.write_bytes(up.encoded(dict(secret='local', list=['other'])))
        self.meta = self.pkg / 'package.json'
        self.meta.write_bytes(up.encoded({'name': 'lib', 'versions': {'2.0.0': {}},
                                          'dist-tags': {'latest': '2.0.0', 'private': '2.0.0'}}))
        (self.pkg / 'lib-2.0.0.tgz').write_bytes(b'local')
        self.entry = 'npm/lib/lib-1.0.0.tgz'
        self.tarball = self.pkg / 'lib-1.0.0.tgz'
        self.hashes = {self.entry: up.digest(b'incoming')}
        self.inventory = {'npm': {'lib': ['1.0.0']}}
        self.z = zipfile.ZipFile('test.zip', 'w')
        self.addCleanup(self.z.close)
        self.z.writestr(self.entry, b'incoming')
        self.z.writestr('npm/lib/package.json', up.encoded(
            dict(latest='1.0.0', versions={'1.0.0': {'dist': {'shasum': 'new'}}}, time={}, readme='Help')))

    def plan(self):
        return up.plan(self.z, self.hashes, self.inventory)

    def test_additive_and_repeatable(self):
        up.install(self.z, *self.plan())
        local = json.loads(self.meta.read_bytes())
        self.assertEqual(local['readme'], 'Help')
        self.assertEqual(set(local['versions']), {'1.0.0', '2.0.0'})
        self.assertEqual(local['dist-tags'], {'latest': '2.0.0', 'private': '2.0.0'})
        self.assertEqual(json.loads(self.db.read_bytes()), {'secret': 'local', 'list': ['other', 'lib']})
        self.assertEqual(self.plan(), ({}, {}))

    def test_keep_existing_readme(self):
        local = json.loads(self.meta.read_bytes())
        local['readme'] = 'Private manual'
        self.meta.write_bytes(up.encoded(local))
        up.install(self.z, *self.plan())
        self.assertEqual(json.loads(self.meta.read_bytes())['readme'], 'Private manual')

    def test_conflict_stops_before_writes(self):
        self.tarball.write_bytes(b'private')
        with self.assertRaisesRegex(ValueError, 'Conflict'):
            self.plan()
        self.assertEqual(self.tarball.read_bytes(), b'private')
        self.assertFalse(list(Path('backups').iterdir()))

    def test_write_failure_restores_local_metadata(self):
        previous = self.meta.read_bytes()
        put = up.put

        def fail_db(path, data):
            if path == self.db:
                raise OSError('fixture')
            put(path, data)

        with patch.object(up, 'put', fail_db), self.assertRaises(OSError):
            up.install(self.z, *self.plan())
        self.assertEqual(self.meta.read_bytes(), previous)
        self.assertFalse(self.tarball.exists())

    def test_keep_local_plugin_versions(self):
        local = {'plugins': [{'name': 'lib', 'versions': [{'version': '2'}]}]}
        new = {'plugins': [{'name': 'lib', 'versions': [{'version': '1'}]}]}
        up.merge_index(up.merge_index(local, new), new)
        self.assertEqual(local['plugins'][0]['versions'], [{'version': '2'}, {'version': '1'}])
