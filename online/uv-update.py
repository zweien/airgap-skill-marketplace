"""Build an offline uv update with optional pinned CPython interpreter downloads."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import sys
import zipfile

PROGRAM = Path(sys.argv[0]).resolve()
GUIDE = ('deploy/mirror-portal/app.js', 'deploy/mirror-portal/index.html', 'deploy/mirror-portal/style.css')
CLIENT = 'client/setup-uv.py'
STORE = Path('deploy/pypi/packages')
RUNTIME = 'deploy/mirror-portal/runtime-downloads/python/'
INDEX = RUNTIME + 'index.json'


def check(ok, msg):
    if not ok:
        raise SystemExit(msg)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def runtime_files(index):
    build = index['build']
    check(re.fullmatch(r'\d{8}', build) and index['files'], 'Invalid runtime release')
    files = {}
    for f in index['files']:
        target = {'win': 'pc-windows-msvc', 'linux': 'unknown-linux-gnu'}[f['os']]
        check(re.fullmatch(r'3\.\d+\.\d+', f['version']), 'Invalid CPython version')
        name = 'cpython-' + f['version'] + '+' + build + '-x86_64-' + target + '-install_only_stripped.tar.gz'
        check(f['name'] == name and name not in files, 'Invalid runtime filename')
        files[name] = f
    return {RUNTIME + build + '/' + name: info for name, info in files.items()}


def build(base, wheel_dir, output, python_dir=None, uv_base=None, python_base=None, settings_only=False):
    root = PROGRAM.parents[1]
    client = runpy.run_path(str(root / CLIENT))
    specs = client['WHEELS']
    win, linux = specs['Windows'], specs['Linux']
    with zipfile.ZipFile(base) as z:
        old = json.loads(z.read('manifest.json'))
        check(old['python/' + win[0]] == win[1], 'Unexpected base Windows uv version')
        previous = {f: [old['files/' + f]] for f in GUIDE}
    check(not (settings_only and python_dir), 'Choose either settings or runtimes')
    for baseline in (uv_base, python_base):
        if not baseline:
            continue
        with zipfile.ZipFile(baseline) as z:
            prior = json.loads(z.read('manifest.json'))['hashes']
            for f in (*GUIDE, CLIENT):
                if f in prior:
                    previous.setdefault(f, [None]).append(prior[f])
    data = {'__main__.py': PROGRAM.read_bytes(),
            'portal_upgrade.py': (root / 'online/portal-update.py').read_bytes(),
            'README.md': PROGRAM.with_suffix('.md').read_bytes()}
    if settings_only:
        data['README.md'] = (root / 'online/uv-user-config.md').read_bytes()
    else:
        wheel = wheel_dir / linux[0]
        check(sha(wheel.read_bytes()) == linux[1], 'Invalid Linux wheel')
        data[(STORE / wheel.name).as_posix()] = wheel.read_bytes()
    for f in (*GUIDE, CLIENT):
        if settings_only and f.endswith('.css'):
            continue
        data[f] = (root / f).read_bytes().replace(b'\r\n', b'\n')
    if python_dir:
        data[INDEX] = (root / 'online/python-runtimes.json').read_bytes().replace(b'\r\n', b'\n')
        index = json.loads(data[INDEX])
        check(index['uv'] == client['VERSION'], 'Interpreter list must match the uv client')
        data['README.md'] = (root / 'online/python-update.md').read_bytes()
        for path, info in runtime_files(index).items():
            archive = (python_dir / info['name']).read_bytes()
            check(len(archive) == info['bytes'] and sha(archive) == info['sha256'], 'Invalid archive: ' + path)
            data[path] = archive
    meta = dict(previous=previous, win=win, linux=linux, settings_only=settings_only,
                hashes={k: sha(v) for k, v in data.items()})
    with zipfile.ZipFile(output, 'x', zipfile.ZIP_DEFLATED) as z:
        for name, content in data.items():
            z.writestr(name, content, compress_type=zipfile.ZIP_STORED if name.endswith(('.whl', '.tar.gz')) else zipfile.ZIP_DEFLATED)
        z.writestr('manifest.json', json.dumps(meta))
    Path(str(output) + '.sha256').write_bytes((current(output) + '  ' + output.name + '\n').encode())
    print(output, output.stat().st_size, 'bytes')


def safe(name):
    path = Path(name)
    check(not path.is_absolute() and '..' not in path.parts and path.resolve() == Path.cwd() / path,
          'Unexpected deployment path: ' + name)
    return path


def current(path):
    if not path.is_file():
        return None
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def health(portal, meta, updated):
    def fetch(url):
        return portal.compose('exec', '-T', 'mirror-portal', 'curl', '-fsS', '--max-time', '15',
                              url, output=True)
    origin = 'http://127.0.0.1:8080/'
    fetch(origin + 'mirror-portal-health')
    if updated:
        links = [(f, Path(f).name) for f in GUIDE if f in meta['hashes']] + [(CLIENT, 'downloads/client/setup-uv.py')]
        for f, url in links:
            check(sha(fetch(origin + url).encode()) == meta['hashes'][f], 'Unexpected content: ' + url)
        index = fetch('http://pypiserver:8080/simple/uv/')
        for name, _ in (meta['win'], meta['linux']):
            check(name in index, 'Missing in index: ' + name)
        if INDEX in meta['hashes']:
            base = origin + 'downloads/runtimes/python/'
            data = fetch(base + 'index.json')
            check(sha(data.encode()) == meta['hashes'][INDEX], 'Interpreter index unavailable')
            urls = [base + path[len(RUNTIME):].replace('+', '%2B') for path in runtime_files(json.loads(data))]
            portal.compose('exec', '-T', 'mirror-portal', 'curl', '--fail-early', '-fsSI', *urls, output=True)


def run(action):
    with zipfile.ZipFile(PROGRAM) as z:
        manifest = z.read('manifest.json')
        meta = json.loads(manifest)
        wheel = (STORE / meta['linux'][0]).as_posix()
        managed = [CLIENT] if meta['settings_only'] else [wheel, CLIENT]
        if INDEX in meta['hashes']:
            for path, info in runtime_files(json.loads(z.read(INDEX))).items():
                check(meta['hashes'][path] == info['sha256'] and z.getinfo(path).file_size == info['bytes'], path)
                managed.append(path)
            managed.append(INDEX)
        managed.extend(GUIDE[:2] if meta['settings_only'] else GUIDE)
        expected = {'__main__.py', 'portal_upgrade.py', 'README.md', *managed}
        check(set(meta['hashes']) == expected and set(z.namelist()) == expected | {'manifest.json'}
              and len(z.namelist()) == len(expected) + 1, 'Unexpected ZIP contents')
        for name in expected:
            check(sha(z.read(name)) == meta['hashes'][name], 'SHA-256 failed: ' + name)
        print('Verified uv files.')
        if action == 'verify':
            return
        import portal_upgrade as portal
        release = sha(manifest)
        safe(str(portal.BACKUPS))
        check(Path('deploy/.env').is_file() and Path(CLIENT).parent.is_dir(),
              'Run from the existing deployment root.')
        running = portal.compose('ps', '--status', 'running', '--services', output=True).split()
        check({'pypiserver', 'mirror-portal'} <= set(running), 'Check running services and COMPOSE_PROJECT_NAME')
        health(portal, meta, False)
        rollback = action == 'rollback'
        changes = {}
        if rollback:
            backups = sorted(f for f in portal.BACKUPS.glob('*/manifest.json') if not (f.parent / 'restored').exists())
            check(backups, 'No active backup')
            folder = backups[-1].parent
            info = json.loads(backups[-1].read_bytes())
            check(info['release'] == release, 'Only the most recent release can be rolled back')
            for name, digest in info['paths'].items():
                check(name in managed, 'Unexpected backup path')
                path = safe(name)
                check(current(path) == digest, 'Changed since update: ' + name)
                prior = safe(str(folder / path))
                changes[path] = prior.read_bytes() if prior.is_file() else None
        else:
            win, digest = meta['win']
            check(current(safe(str(STORE / win))) == digest, 'Expected original Windows wheel: ' + win)
            if meta['settings_only']:
                check(current(safe(wheel)) == meta['linux'][1], 'Install the uv or Python runtime update first.')
            for name in managed:
                path = safe(name)
                before = current(path)
                if before == meta['hashes'][name]:
                    continue
                check(before in meta['previous'].get(name, [None]), 'Unexpected local version: ' + name)
                changes[path] = z.read(name)
            needed = sum(len(v) for v in changes.values()) + 16 * 1024**2
            check(shutil.disk_usage('deploy').free >= needed, 'Insufficient free space in deploy/')
        print('Pending:', len(changes), *map(str, changes))
        if action == 'check':
            return
        if not changes:
            health(portal, meta, True)
            return
        if not rollback:
            folder, _ = portal.save(changes, release)
        original = {}

        def write(path, content):
            if content is None:
                path.unlink(missing_ok=True)
            else:
                portal.put(path, content, 0o644)

        try:
            for path, content in changes.items():
                original[path] = path.read_bytes() if path.exists() else None
                write(path, content)
            health(portal, meta, not rollback)
            if rollback:
                (folder / 'restored').touch()
        except (SystemExit, KeyboardInterrupt, Exception):
            for path in reversed(list(original)):
                write(path, original[path])
            if not rollback:
                (folder / 'restored').touch()
            raise
        print('Done:', action)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    if PROGRAM.suffix.lower() == '.zip':
        parser.add_argument('action', choices=['verify', 'check', 'apply', 'rollback'], nargs='?', default='check')
        run(parser.parse_args().action)
    else:
        for param in ('base', 'wheel_dir', 'output'):
            parser.add_argument(param, type=Path)
        parser.add_argument('--python-dir', type=Path, help='Directory of verified standalone CPython archives')
        parser.add_argument('--uv-base', type=Path, help='Also support this previously deployed uv patch')
        parser.add_argument('--python-base', type=Path, help='Also support this previous Python runtime patch')
        parser.add_argument('--settings-only', action='store_true', help='Update client configuration without shipping binaries')
        build(**vars(parser.parse_args()))
