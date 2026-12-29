import ctypes
import os
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

client = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'client/setup-uv.py'))
INDEX = 'http://mirror:8081/simple/'
MIRROR = 'http://mirror/downloads/runtimes/python'


class ClientSettings(unittest.TestCase):
    def test_refresh_only_managed_settings(self):
        old = b'concurrent-downloads = 4\r\n[pip]\r\nstrict = true\r\n'
        config = client['user_config']
        first = config('uv.toml', old, INDEX, None)
        self.assertIn(b'python-downloads = "never"', first)
        second = config('uv.toml', first, INDEX, MIRROR)
        self.assertTrue(second.endswith(old))
        self.assertEqual(second.count(INDEX.encode()), 1)
        self.assertIn(MIRROR.encode(), second)
        self.assertNotIn(b'"never"', second)
        self.assertEqual(config('uv.toml', second, INDEX, MIRROR), second)

    def test_protect_existing_sources(self):
        for data in (b'[[index]]\nurl="https://other"', b'[pip]\nindex-url="https://other"',
                     b'python-downloads="never"', b'# >>> IDRL uv >>>\n'):
            with self.subTest(data=data), self.assertRaises(SystemExit):
                client['user_config']('uv.toml', data, INDEX, MIRROR)

    def test_bash_profile(self):
        new = client['profile_data'](b'export EDITOR=vim')
        self.assertTrue(new.startswith(b'export EDITOR=vim\n'))
        self.assertEqual(new.count(b'export PATH='), 1)
        self.assertEqual(new, client['profile_data'](new))

    def test_windows_user_path(self):
        reg = MagicMock()
        reg.KEY_QUERY_VALUE, reg.KEY_SET_VALUE = 1, 2
        dest = r'C:\Profiles\test\.local\share\idrl\uv\0.12.24'
        keep = r'%USERPROFILE%\bin;C:\Tools'
        reg.QueryValueEx.return_value = (keep + ';' + dest.upper() + '\\', reg.REG_EXPAND_SZ)
        with patch.dict(sys.modules, {'winreg': reg}), patch.object(ctypes, 'windll', create=True):
            client['windows_path'](dest)
            reg.CreateKeyEx.assert_called_once_with(reg.HKEY_CURRENT_USER, 'Environment', 0, 3)
            updated = dest + ';' + keep
            reg.SetValueEx.assert_called_once_with(reg.CreateKeyEx().__enter__(), 'Path', 0,
                                                   reg.REG_EXPAND_SZ, updated)
            reg.QueryValueEx.return_value = (updated, reg.REG_EXPAND_SZ)
            client['windows_path'](dest)
            self.assertEqual(reg.SetValueEx.call_count, 1)

    def test_restore_on_path_failure(self):
        configure = client['configure']
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {'APPDATA': folder}):
            config = Path(folder) / 'uv/uv.toml'
            config.parent.mkdir()
            old = b'concurrent-downloads = 5\n'
            config.write_bytes(old)
            with patch.dict(configure.__globals__, {'windows_path': MagicMock(side_effect=OSError)}), \
                    patch('subprocess.run'), self.assertRaises(OSError):
                configure(Path(folder), INDEX, MIRROR, True)
            self.assertEqual(config.read_bytes(), old)
            self.assertEqual(next(config.parent.glob('*.bak')).read_bytes(), old)
