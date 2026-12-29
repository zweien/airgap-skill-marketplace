"""Build an offline portal updater, or run its embedded installation commands."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

COMPOSE = Path('deploy/docker-compose.yml')
BLOCK = re.compile(r'(?ms)^  # BEGIN mirror-catalog\n.*?^  # END mirror-catalog\n')
PORTAL = Path('deploy/mirror-portal')
INDEX = PORTAL / 'dsh-market/index.json'
PROGRAM = Path(sys.argv[0]).resolve()
BACKUPS = Path('backups/mirror-portal')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def build():
    os.chdir(Path(__file__).resolve().parents[1])
    stamp = time.strftime('%Y%m%d-%H%M%S', time.gmtime())
    archive = Path('dist') / ('idrl-portal-' + stamp + '.pyz')
    archive.parent.mkdir(exist_ok=True)
    # An explicit allowlist excludes site configuration, certificates, caches and runtime downloads.
    files = [PORTAL / path for path in (
        'index.html', 'app.js', 'common.js', 'style.css', 'directory.css', 'layers.svg',
        'catalog.js', 'nginx.conf', 'dsh-market/index.html', 'dsh-market/dsh-market.css',
        'requests.html', 'requests.css', 'requests.js',
        'dsh-market/dsh-market.js', 'dsh-market/index.json', 'brand/tokens-values.css',
        'brand/fonts/InterVariable.woff2', 'brand/fonts/Inter-LICENSE.txt',
        'brand/logo/lockup-idrl.svg', 'brand/logo/lockup-idrl-reverse.svg', 'brand/logo/favicon.svg'
    )]
    files += [Path('deploy/catalog') / name for name in ('catalog.py', 'updates.py', 'dependency_bundle.py', 'downloads.py')]
    files.append(Path('deploy/scripts/import-deps.sh'))
    files.append(Path('client/setup-uv.py'))
    with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as z:
        z.write(PROGRAM, '__main__.py')
        z.writestr('service.yml', BLOCK.search(COMPOSE.read_text(encoding='utf8')).group())
        for path in files:
            data = path.read_bytes()
            if path.suffix != '.woff2':
                data = data.replace(b'\r\n', b'\n')
            z.writestr('files/' + path.as_posix(), data)
    checksum = digest(archive.read_bytes())
    Path(str(archive) + '.sha256').write_bytes((checksum + '  ' + archive.name + '\n').encode())
    bundle = archive.with_suffix('.zip')
    with zipfile.ZipFile(bundle, 'x', zipfile.ZIP_DEFLATED) as z:
        z.write(archive, archive.name)
        z.write(str(archive) + '.sha256', archive.name + '.sha256')
        z.write('docs/mirror-portal-update.md', 'README.md')
        for name in ('build-requests.cmd', 'build-requests.ps1', 'sync-npm-delta.ps1',
                     'sync-pypi-delta.ps1', 'verdaccio-staging.yaml'):
            z.write(Path('online') / name, 'online/' + name)
    print(bundle, 'SHA-256:', digest(bundle.read_bytes()))
    return bundle


def compose(*args, output=False):
    return subprocess.run(['docker', 'compose', '-f', str(COMPOSE), '--env-file', 'deploy/.env', *args],
                          stdout=subprocess.PIPE if output else None, check=True, encoding='utf-8').stdout


def planned():
    if not (PORTAL / 'config.js').is_file() or not Path('deploy/.env').is_file():
        raise SystemExit('Run from the existing installation root containing deploy/.env and mirror-portal/config.js.')
    config = COMPOSE.read_text(encoding='utf8')
    if not re.search(r'^  mirror-portal:\s*$', config, re.M):
        raise SystemExit('Expected mirror-portal in deploy/docker-compose.yml.')
    with zipfile.ZipFile(PROGRAM) as z:
        service = z.read('service.yml').decode()
        if '  mirror-downloads:' not in config:
            service = service.replace('      - download_stats:/metrics\n', '')
        other = BLOCK.sub('', config)
        if re.search(r'^  mirror-(?:catalog|updates):', other, re.M):
            raise SystemExit('Custom mirror service found. Merge manually.')
        if BLOCK.search(config):
            config = BLOCK.sub(lambda _: service, config, count=1)
        else:
            config = config.replace('  mirror-portal:\n', service + '\n  mirror-portal:\n', 1)
        changes = {COMPOSE: config.encode()}
        for member in z.namelist():
            if member.startswith('files/'):
                path = Path(member[6:])
                if path == INDEX and path.exists():
                    continue
                changes[path] = z.read(member)
    for path in changes:
        if Path.cwd() not in path.resolve().parents or path.is_symlink():
            raise SystemExit('Unexpected target: ' + str(path))
    return {p: data for p, data in changes.items() if not p.exists() or p.read_bytes() != data}


def put(path, data, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temp.write(data)
    try:
        os.chmod(temp.name, mode)
        os.replace(temp.name, path)
    finally:
        if os.path.exists(temp.name):
            os.unlink(temp.name)


def start(catalog):
    # Recreate only the portal and its helpers. nginx.conf itself is a bind mount.
    updates = '  mirror-updates:' in COMPOSE.read_text(encoding='utf8')
    services = ['mirror-portal']
    if catalog:
        services.insert(0, 'mirror-catalog')
    if updates:
        services.insert(0, 'mirror-updates')
    compose('up', '-d', '--pull', 'never', '--no-deps', '--force-recreate', '--wait',
            '--wait-timeout', '240', *services)
    curl = ['exec', '-T', 'mirror-portal', 'curl', '-fsS', '--max-time', '15']
    compose(*curl, 'http://127.0.0.1:8080/mirror-portal-health')
    if updates:
        compose(*curl, 'http://127.0.0.1:8080/updates/health')
    if catalog:
        url = 'http://127.0.0.1:8080/catalog/'
        result = json.loads(compose(*curl, url + 'packages', output=True))
        if result.get('errors'):
            raise RuntimeError('Index failed: ' + str(result['errors']))
        print('\nLocal catalog:', len(result['items']), 'entries')
        for source in ['skill', 'suite']:
            try:
                result = json.loads(compose(*curl, url + source, output=True))
                print(source, len(result['items']))
            except (subprocess.CalledProcessError, KeyError, ValueError):
                print('Warning:', source, 'unavailable. Check SkillHub and refresh.')


def save(changes, release):
    folder = BACKUPS / (time.strftime('%Y%m%d-%H%M%S') + '-' + release[:10])
    folder.mkdir(parents=True, mode=0o700)
    paths = {}
    for path, data in changes.items():
        paths[path.as_posix()] = digest(data)
        if path.exists():
            dest = folder / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, dest)
    config = COMPOSE.read_text(encoding='utf8')
    info = dict(paths=paths, release=release, catalog='  mirror-catalog:' in config,
                updates='  mirror-updates:' in config)
    (folder / 'manifest.json').write_text(json.dumps(info), encoding='utf8')
    print('Backup:', folder, flush=True)
    return folder, info


def restore(folder, info, automatic=False):
    if not automatic:
        for path, expected in info['paths'].items():
            if not Path(path).exists() or digest(Path(path).read_bytes()) != expected:
                raise SystemExit('Changed since upgrade. Review before restoring: ' + path)
    if not info.get('updates') and '  mirror-updates:' in COMPOSE.read_text(encoding='utf8'):
        compose('rm', '-s', '-f', 'mirror-updates')
    if not info['catalog'] and '  mirror-catalog:' in COMPOSE.read_text(encoding='utf8'):
        compose('rm', '-s', '-f', 'mirror-catalog')
    for name in info['paths']:
        path = Path(name)
        prior = folder / path
        if prior.exists():
            put(path, prior.read_bytes(), prior.stat().st_mode & 0o777)
        elif path.exists():
            path.unlink()
    start(info['catalog'])
    (folder / 'restored').touch()
    print('\nRestored', folder)


def run(release=None):
    parser = argparse.ArgumentParser(description='IDRL 离线门户升级。请在现有部署根目录执行。')
    parser.add_argument('action', choices=['check', 'apply', 'rollback'], nargs='?', default='check')
    args = parser.parse_args()
    if release is None:
        release = digest(PROGRAM.read_bytes())
        if Path(str(PROGRAM) + '.sha256').read_text(encoding='ascii').split()[0].lower() != release:
            raise SystemExit('SHA-256 mismatch')
    if args.action == 'rollback':
        backups = sorted(p for p in BACKUPS.glob('*/manifest.json') if not (p.parent / 'restored').exists())
        if not backups:
            raise SystemExit('No active backup found.')
        info = json.loads(backups[-1].read_text(encoding='utf8'))
        if info['release'] != release:
            raise SystemExit('Use the updater from the most recent upgrade.')
        restore(backups[-1].parent, info)
        return
    changes = planned()
    if not compose('ps', '--status', 'running', '-q', 'mirror-portal', output=True).strip():
        raise SystemExit('Running mirror-portal not found. Check COMPOSE_PROJECT_NAME and deployment root.')
    compose('config', '--quiet')
    print('SHA-256 OK. Pending changes:', len(changes))
    for path in changes:
        print(' ', path)
    if args.action == 'check':
        return
    if not changes:
        print('Already current.')
        return
    folder, info = save(changes, release)
    try:
        for path, data in changes.items():
            put(path, data, 0o755 if path.suffix == '.sh' else 0o644)
        compose('config', '--quiet')
        start(True)
    except (Exception, KeyboardInterrupt):
        print('Upgrade failed, restoring previous portal.', flush=True)
        restore(folder, info, automatic=True)
        raise
    print('Updated. Roll back with: python3', PROGRAM, 'rollback')


if __name__ == '__main__':
    if PROGRAM.suffix == '.pyz':
        run()
    else:
        build()
