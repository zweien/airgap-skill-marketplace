"""Run in the existing pypiserver image with deploy/catalog on PYTHONPATH."""
import json
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import catalog


class CatalogTests(unittest.TestCase):
    def test_description_matches_requested_release_and_is_plain_text(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(catalog, 'PYPI', Path(folder)):
            for v in ('1.0', '2.0'):
                with zipfile.ZipFile(Path(folder, f'demo_pkg-{v}-py3-none-any.whl'), 'w') as wheel:
                    wheel.writestr(f'demo_pkg-{v}.dist-info/METADATA', f'Summary: Demo\n\n说明 <b>{v}</b>')
            self.assertEqual(catalog.python_description('demo-pkg', '2.0'), '说明 <b>2.0</b>')
            self.assertEqual(catalog.python_description('demo-pkg', '3.0'), '')
            self.assertEqual(catalog.python_description('../demo-pkg', '1.0'), '')

    def test_only_downloadable_versions_and_scoped_packages(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(catalog, 'NPM', Path(folder)):
            pkg = Path(folder, '@team', 'tool')
            pkg.mkdir(parents=True)
            data = {'name': '@team/tool', 'dist-tags': {'latest': '2.0.0'},
                    'versions': {'1.0.0': {}, '2.0.0': {}}}
            (pkg / 'package.json').write_text(json.dumps(data))
            (pkg / 'tool-1.0.0.tgz').write_bytes(b'fixture')
            rows = list(catalog.npm_rows())
            self.assertEqual([v['version'] for v in rows[0]['versions']], ['1.0.0'])
            plugin = {'name': '@team/tool', 'title': {}, 'description': {},
                      'versions': [{'version': '2.0.0'}, {'version': '1.0.0'}]}
            dsh, index = catalog.plugins(rows, {'plugins': [plugin]})
            self.assertEqual(dsh[0]['name'], '@team/tool')
            self.assertEqual(index['plugins'][0]['versions'], [{'version': '1.0.0'}])
            (pkg / 'tool-2.0.0.tgz').write_bytes(b'fixture')
            self.assertEqual(list(catalog.npm_rows())[0]['versions'][0]['version'], '2.0.0')

    def test_wheels_merged_by_release(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(catalog, 'PYPI', Path(folder)):
            for tag in ('win_amd64', 'manylinux1_x86_64'):
                filename = 'test_pkg-1.2.3-cp312-cp312-' + tag + '.whl'
                with zipfile.ZipFile(Path(folder, filename), 'w') as wheel:
                    wheel.writestr('test_pkg-1.2.3.dist-info/METADATA', 'Summary: A test\nRequires-Dist: other\n')
            row, = catalog.python_rows()
            self.assertEqual(row['name'], 'test-pkg')
            self.assertEqual(row['summary'], 'A test')
            self.assertEqual(len(row['versions'][0]['platforms']), 2)
            self.assertEqual(row['versions'][0]['dependencies'], ['other'])

    def test_public_versions_only(self):
        public = dict(visibility='PUBLIC', status='ACTIVE', resolutionMode='PUBLISHED',
                      publishedVersion=dict(status='PUBLISHED', version='1.0.0'))
        self.assertTrue(catalog.public_skill(public))
        for diff in [dict(visibility='PRIVATE'), dict(visibility='NAMESPACE_ONLY'),
                     dict(hidden=True), dict(resolutionMode='DRAFT'), dict(publishedVersion=None),
                     dict(status='ARCHIVED'), dict(publishedVersion=dict(status='DRAFT'))]:
            self.assertFalse(catalog.public_skill({**public, **diff}))

    @patch('catalog.hub')
    def test_live_access_check_for_suite_and_members(self, hub):
        suite = dict(namespace='global', slug='tools', displayName='Tools', summary='',
                     available=True, status='PUBLISHED', visibility='PUBLIC', hidden=False,
                     suiteStatus='ACTIVE', version='1.0.0', publishedAt='2026-01-01T01:02:03Z',
                     members=[dict(namespace='team', slug='shown', browsable=True),
                              dict(namespace='team', slug='secret', browsable=False)])
        hub.return_value = suite
        self.assertEqual(catalog.suite('global/tools')['members'], ['team/shown'])
        for diff in [dict(hidden=True), dict(status='DRAFT'), dict(visibility='PRIVATE'),
                     dict(available=False), dict(yankedAt='2026-02-02')]:
            hub.return_value = {**suite, **diff}
            self.assertIsNone(catalog.detail('suite', 'global/tools', ''))

    @patch('catalog.hub')
    def test_pagination(self, hub):
        hub.side_effect = [dict(items=[1], page=0, total=2), dict(items=[2], page=1, total=2)]
        self.assertEqual(list(catalog.pages('web/skills')), [1, 2])
        self.assertEqual(hub.call_args.args[0], 'web/skills?page=1&size=50')


if __name__ == '__main__':
    unittest.main()
