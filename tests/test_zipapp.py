"""Exercise the real release entry points without a mirror, Docker or third-party packages."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]


class ZipAppTest(unittest.TestCase):
    def invoke(self, path, *args):
        return subprocess.run([sys.executable, '-I', '-S', str(path), *args],
                              cwd=self.work, capture_output=True, timeout=30)

    def success(self, path, *args):
        result = self.invoke(path, *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def build_sample(self, root):
        # Copy only release inputs. All output, including dist/, stays in the temporary tree.
        for rel in ('client/setup-uv.py', 'online/combined-update.py', 'online/portal-update.py', 'online/build-requests.cmd',
                    'online/build-requests.ps1', 'online/sync-npm-delta.ps1', 'online/sync-pypi-delta.ps1',
                    'online/verdaccio-staging.yaml', 'deploy/docker-compose.yml',
                    'deploy/scripts/import-deps.sh', 'deploy/nginx/skillhub-proxy.conf.example',
                    'docs/combined-update.md', 'docs/mirror-portal-update.md'):
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / rel, root / rel)
        portal = 'deploy/mirror-portal'
        shutil.copytree(ROOT / portal, root / portal, ignore=shutil.ignore_patterns('runtime-downloads'))
        (root / portal / 'dsh-market/index.json').write_text('{"plugins":[]}')
        # Stub only build-time package inspection so the smoke test needs no PyPI access.
        catalog = root / 'deploy/catalog'
        catalog.mkdir()
        (catalog / 'catalog.py').write_text(
            "def stamp(f): return 1\ndef distribution(f, revision): return ('demo', '1.0')\n")
        (catalog / 'dependency_bundle.py').write_text("NPM_VERSION = r'[0-9.]+'\n")
        (catalog / 'updates.py').touch()
        (catalog / 'downloads.py').touch()
        npm = root / 'npm/demo'
        npm.mkdir(parents=True)
        (npm / 'demo-1.0.0.tgz').write_bytes(b'fixture')
        entry = dict(name='demo', version='1.0.0', dist=dict(shasum=hashlib.sha1(b'fixture').hexdigest()))
        (npm / 'package.json').write_text(json.dumps({
            'name': 'demo', 'versions': {'1.0.0': entry}, 'dist-tags': {'latest': '1.0.0'}}))
        wheel = root / 'python/demo-1.0-py3-none-any.whl'
        wheel.parent.mkdir()
        with zipfile.ZipFile(wheel, 'w') as z:
            z.writestr('demo.py', '')
        projects = root / 'online/projects'
        projects.mkdir()
        (projects / 'archive-win312.md').touch()
        (projects / 'archive-win312.txt').write_text(
            'demo==1.0 --hash=sha256:' + hashlib.sha256(wheel.read_bytes()).hexdigest())
        self.success(root / 'online/combined-update.py', '--npm', npm.parent, '--pypi', wheel.parent)
        return next((root / 'dist').glob('idrl-upgrade-*.zip'))

    def test_direct_execution(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / 'offline test'
            self.work = root / 'empty'
            self.work.mkdir(parents=True)
            full = self.build_sample(root)
            delta = root / 'delta.zip'
            self.success(ROOT / 'online/portal-delta.py', full, full, delta)
            uv = root / 'uv.zip'
            # Small fixture wheels exercise the same archive entry point without downloads.
            (root / 'client/setup-uv.py').write_text(
                "VERSION='fixture'\nWHEELS={'Windows':('win.whl','old'),'Linux':('linux.whl','" +
                hashlib.sha256(b'wheel').hexdigest() + "')}")
            (root / 'linux.whl').write_bytes(b'wheel')
            with zipfile.ZipFile(root / 'base.zip', 'w') as z:
                z.writestr('manifest.json', json.dumps({'python/win.whl': 'old',
                    'files/deploy/mirror-portal/app.js': 'old',
                    'files/deploy/mirror-portal/style.css': 'old',
                    'files/deploy/mirror-portal/index.html': 'old'}))
            for filename in ('uv-update.py', 'uv-update.md', 'python-update.md', 'uv-user-config.md'):
                shutil.copyfile(ROOT / 'online' / filename, root / 'online' / filename)
            self.success(root / 'online/uv-update.py', root / 'base.zip', root, uv)
            runtime = root / 'python.zip'
            filename = 'cpython-3.12.15+20261003-x86_64-pc-windows-msvc-install_only_stripped.tar.gz'
            (root / filename).write_bytes(b'python')
            (root / 'online/python-runtimes.json').write_text(json.dumps(dict(
                build='20261003', uv='fixture', files=[dict(version='3.12.15', os='win', bytes=6,
                name=filename, sha256=hashlib.sha256(b'python').hexdigest())])))
            args = (root / 'online/uv-update.py', root / 'base.zip', root, runtime,
                    '--uv-base', uv, '--python-dir', root)
            self.success(*args)
            (root / filename).write_bytes(b'broken')
            self.assertIn(b'Invalid archive', self.invoke(*args).stderr)
            settings = root / 'settings.zip'
            self.success(root / 'online/uv-update.py', root / 'base.zip', root, settings,
                         '--settings-only', '--uv-base', uv, '--python-base', runtime)
            with zipfile.ZipFile(settings) as z:
                self.assertFalse(any(k.endswith(('.whl', '.tar.gz')) for k in z.namelist()))
            ranking = root / 'ranking.zip'
            for filename in ('download-update.py', 'download-update.md'):
                shutil.copyfile(ROOT / 'online' / filename, root / 'online' / filename)
            shutil.copyfile(ROOT / 'deploy/catalog/downloads.conf', root / 'deploy/catalog/downloads.conf')
            self.success(root / 'online/download-update.py', ranking, full)
            for path in (full, delta, uv, runtime, settings, ranking):
                with self.subTest(archive=path.name):
                    expected = Path(str(path) + '.sha256').read_text().split()[0]
                    self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), expected)
                    self.success(path, 'verify')
                    help_text = self.success(path, '--help')
                    for verb in (b'verify', b'check', b'apply', b'rollback'):
                        self.assertIn(verb, help_text)
                    # Both invocations must refuse a non-deployment directory without writing to it.
                    default = self.invoke(path)
                    self.assertNotEqual(default.returncode, 0)
                    self.assertEqual(default.stderr, self.invoke(path, 'check').stderr)
                    self.assertEqual(list(self.work.iterdir()), [])
                    broken = root / 'broken.zip'
                    with zipfile.ZipFile(path) as src, zipfile.ZipFile(broken, 'w') as dst:
                        self.assertIn('__main__.py', src.namelist())
                        for name in src.namelist():
                            dst.writestr(name, b'changed' if name == 'README.md' else src.read(name))
                    self.assertNotEqual(self.invoke(broken, 'verify').returncode, 0)
