import runpy
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import catalog
import downloads


class DownloadTests(unittest.TestCase):
    def test_dedicated_paths_and_complete_transfers(self):
        read = downloads.transfer
        self.assertEqual(read(b'4873 500 500 /@team/tool/-/tool-1.0.0-rc.2.tgz'),
                         ('npm', '@team/tool', '1.0.0-rc.2'))
        self.assertEqual(read(b'8080 1 1 /packages/test_pkg-1.2-py3-none-any.whl'),
                         ('python', 'test-pkg', '1.2'))
        for line in (b'8080 0 0 /packages/x-1.0.zip', b'8080 1 2 /packages/x-1.0.zip',
                     b'8080 1 1 /simple/x-1.0.zip', b'8080 1 1 /packages/../x-1.0.zip',
                     b'4873 1 1 /a/-/b-1.0.tgz', b'4873 1 1 /a/-/a-1.0.tgz?bad=1',
                     b'8080 1 1 /packages/x-1.0.zip.metadata'):
            self.assertIsNone(read(line))

    def test_offset_replay_and_aggregation(self):
        with tempfile.TemporaryDirectory() as folder, patch('downloads.time.time', return_value=100):
            root = Path(folder)
            self.assertEqual(downloads.consume(root), {})
            log = root / 'events' / '1.log'
            log.write_bytes(b'4873 2 2 /a/-/a-1.tgz\n' * 2 + b'4873 2 2 /a/-/a-')
            for _ in range(2):
                self.assertEqual(downloads.consume(root)[('npm', 'a')], {'1': 2})
            with log.open('ab') as stream:
                stream.write(b'2.tgz\n8080 1 1 /packages/a-1.zip\n')
            rows = dict(items=[dict(kind=k, name='a', versions=[{'version':'1'}])
                               for k in ('npm', 'dsh', 'python')])
            with patch.object(downloads, 'counters', downloads.consume(root)):
                result = downloads.annotated(rows)
                self.assertEqual([r['downloads'] for r in result['items']], [3, 3, 1])
                self.assertEqual(result['items'][1]['versions'][0]['downloads'], 2)
                self.assertNotIn('downloads', rows['items'][0])
            with patch('downloads.time.time', return_value=500):
                downloads.consume(root)
                self.assertFalse(log.exists())
                self.assertEqual(downloads.consume(root)[('npm', 'a')], {'1': 2, '2': 1})

    @patch('catalog.pages')
    def test_private_skill_excluded_even_with_high_count(self, pages):
        skill = dict(namespace='global', slug='one', status='ACTIVE', visibility='PUBLIC',
                     resolutionMode='PUBLISHED', publishedVersion=dict(status='PUBLISHED', version='1.2'),
                     updatedAt='2026-01-01T00:00:00Z', downloadCount=5)
        pages.return_value = [skill, dict(skill, slug='hidden', visibility='PRIVATE', downloadCount=999)]
        public, = catalog.skill_rows()
        self.assertEqual(public['downloads'], 5)
        self.assertEqual(catalog.count(0), 0)
        self.assertIsNone(catalog.count(None))

    @patch('catalog.suite')
    @patch('catalog.pages')
    def test_suite_count_is_separate(self, pages, suite):
        pages.return_value = [dict(namespace='global', slug='a', visibility='PUBLIC',
                                   resourceType='SUITE', available=True, installCount=6)]
        suite.return_value = dict(name='global/a')
        result, = catalog.suite_rows()
        self.assertEqual(result['installs'], 6)
        self.assertNotIn('downloads', result)
        suite.return_value = None
        self.assertEqual(list(catalog.suite_rows()), [])

    def test_compose_migration_is_idempotent(self):
        root = Path(__file__).resolve().parents[1]
        mod = runpy.run_path(str(root / 'online/download-update.py'))
        text = (root / 'deploy/docker-compose.yml').read_text(encoding='utf8')
        block = mod['BLOCK'].search(text).group()
        self.assertEqual(mod['migrate'](text, block), text)
        with self.assertRaises(SystemExit):
            mod['migrate'](text.replace('PYPI_PORT', 'OTHER_PORT'), block)
