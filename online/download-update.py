"""Build or run the offline IDRL download ranking patch (stdlib only)."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import zipfile

PROGRAM = Path(sys.argv[0]).resolve()
COMPOSE = Path('deploy/docker-compose.yml')
GATEWAY = 'mirror-downloads'
SERVICES = ['verdaccio', 'pypiserver', 'mirror-catalog']
FILES = ('deploy/catalog/catalog.py', 'deploy/catalog/downloads.py', 'deploy/catalog/downloads.conf',
         'deploy/mirror-portal/catalog.js', 'deploy/mirror-portal/common.js', 'deploy/mirror-portal/directory.css')
BLOCK = re.compile(r'(?ms)^  # BEGIN mirror-downloads\n.*?^  # END mirror-downloads\n')
MOUNT = '      - download_stats:/metrics\n'
VOLUME = '  download_stats:\n'
ANCHOR = '      - ./mirror-portal/dsh-market:/mirror/dsh:ro\n'


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def build(output, bases):
    root = PROGRAM.parents[1]
    service = BLOCK.search((root / COMPOSE).read_text(encoding='utf8')).group()
    prior = {f: [] for f in FILES}
    for base in bases:
        with zipfile.ZipFile(base) as z:
            manifest = json.loads(z.read('manifest.json'))
            for f in FILES:
                if f.startswith('deploy/catalog/downloads.'):
                    continue
                prior[f].append(manifest['files/' + f])
    payload = {'__main__.py': PROGRAM.read_bytes(), 'portal_upgrade.py': (root / 'online/portal-update.py').read_bytes(),
               'README.md': PROGRAM.with_suffix('.md').read_bytes(), 'gateway.yml': service.encode()}
    for name in FILES:
        payload[name] = (root / name).read_bytes().replace(b'\r\n', b'\n')
    meta = dict(previous=prior, hashes={k: sha(v) for k, v in payload.items()})
    with zipfile.ZipFile(output, 'x', zipfile.ZIP_DEFLATED) as z:
        for name, value in payload.items():
            z.writestr(name, value)
        z.writestr('manifest.json', json.dumps(meta))
    digest = sha(output.read_bytes())
    Path(str(output) + '.sha256').write_bytes((digest + '  ' + output.name + '\n').encode())
    print(output, output.stat().st_size, digest)


def migrate(text, block):
    ports = [line for line in block.splitlines(True) if '_BIND_ADDRESS' in line]
    check(len(ports) == 2 and text.count(ANCHOR) == 1, 'Expected standard catalog and package ports')
    if BLOCK.search(text):
        check(BLOCK.search(text).group() == block and text.count(MOUNT) == 2 and text.count(VOLUME) == 1
              and all(text.count(p) == 1 for p in ports), 'Gateway configuration changed')
        return text
    check('mirror-downloads:' not in text and 'download_stats' not in text and text.count('\nvolumes:\n') == 1,
          'Existing custom gateway or volumes. Review manually.')
    for name, line in zip(SERVICES[:2], ports):
        section = re.search(r'(?ms)^  ' + name + r':\n.*?(?=^  \S|\Z)', text)
        entry = '    ports:\n' + line
        check(section and entry in section.group() and text.count(entry) == 1, 'Custom ports: ' + name)
        text = text.replace(entry, '', 1)
    check(text.count('  # BEGIN mirror-catalog\n') == 1, 'Missing catalog service block')
    return (text.replace('  # BEGIN mirror-catalog\n', block + '\n  # BEGIN mirror-catalog\n')
            .replace(ANCHOR, ANCHOR + MOUNT).replace('\nvolumes:\n', '\nvolumes:\n' + VOLUME))


def safe(path):
    check(not path.is_symlink() and path.resolve() == Path.cwd() / path and not path.is_absolute()
          and '..' not in path.parts, 'Unexpected path: ' + str(path))
    return path


def saved(path):
    return path.read_bytes() if safe(path).is_file() else None


def start(portal, active):
    up = ['up', '-d', '--pull', 'never', '--no-deps']
    # Release published ports before handing them to the gateway. Do not restart SkillHub.
    portal.compose(*up, '--force-recreate', *SERVICES)
    portal.compose(*up, '--wait', '--wait-timeout', '240', *SERVICES, *([GATEWAY] if active else []))
    base = 'http://127.0.0.1:8080/'
    curl = ['exec', '-T', 'mirror-portal', 'curl', '-fsS', '--retry', '6', '--retry-delay', '2']
    result = json.loads(portal.compose(*curl, base + 'catalog/packages', output=True))
    check(not result.get('errors') and (not active or result.get('counting')), 'Catalog or counters unavailable')
    if active:
        portal.compose('exec', '-T', GATEWAY, 'nginx', '-t', '-c', '/etc/idrl/downloads.conf')
    print('Healthy, catalog entries:', len(result['items']))


def run(action):
    with zipfile.ZipFile(PROGRAM) as z:
        manifest = z.read('manifest.json')
        meta = json.loads(manifest)
        expected = {'__main__.py', 'portal_upgrade.py', 'gateway.yml', 'README.md', *FILES}
        check(set(meta['hashes']) == expected and set(z.namelist()) == expected | {'manifest.json'}
              and len(z.namelist()) == len(expected) + 1, 'Unexpected file list')
        for name in expected:
            check(sha(z.read(name)) == meta['hashes'][name], 'Digest mismatch: ' + name)
        print('Verified download ranking update.')
        if action == 'verify':
            return
        import portal_upgrade as portal
        safe(portal.BACKUPS)
        check(Path('deploy/.env').is_file() and safe(COMPOSE).is_file(), 'Run from deployment root.')
        release = sha(manifest)
        rollback = action == 'rollback'
        config = COMPOSE.read_text(encoding='utf8')
        gateway = z.read('gateway.yml').decode()
        changes = {}
        if rollback:
            backups = sorted(p for p in portal.BACKUPS.glob('*/manifest.json') if not (p.parent / 'restored').exists())
            check(backups, 'No active backup')
            folder = backups[-1].parent
            info = json.loads(backups[-1].read_bytes())
            check(info['release'] == release, 'Use the newest update to roll back first.')
            for name, digest in info['paths'].items():
                path = Path(name)
                check(name in FILES or path == COMPOSE, 'Unexpected backup entry')
                check(sha(saved(path) or b'') == digest, 'Changed after upgrade: ' + name)
                changes[path] = saved(folder / path)
            check(COMPOSE not in changes or changes[COMPOSE], 'Missing Compose backup')
        else:
            revised = migrate(config, gateway)
            if revised != config:
                changes[COMPOSE] = revised.encode()
            for name in FILES:
                path = Path(name)
                old, data = saved(path), z.read(name)
                if old == data:
                    continue
                check((old is None and not meta['previous'][name]) or
                      (old is not None and sha(old.replace(b'\r\n', b'\n')) in meta['previous'][name]),
                      'Unrecognized local file: ' + name)
                changes[path] = data
        portal.compose('config', '--quiet')
        running = portal.compose('ps', '--status', 'running', '--services', output=True).split()
        check({'mirror-portal', *SERVICES} <= set(running), 'Check services and COMPOSE_PROJECT_NAME.')
        check(shutil.disk_usage('deploy').free > 32 * 1024**2, 'Low disk space')
        print('Pending:', len(changes), *map(str, changes))
        if action == 'check':
            return
        if not changes:
            check(GATEWAY in running, 'Gateway is not running.')
            return
        if not rollback:
            folder, _ = portal.save(changes, release)
        before = {p: saved(p) for p in changes}

        def write(values):
            for p, content in values.items():
                if content is None:
                    p.unlink(missing_ok=True)
                else:
                    portal.put(p, content, 0o644)

        def switch(values):
            was_active = bool(BLOCK.search(COMPOSE.read_text(encoding='utf8')))
            target = values.get(COMPOSE, COMPOSE.read_bytes()).decode()
            active = bool(BLOCK.search(target))
            if was_active and not active:
                portal.compose('rm', '-s', '-f', GATEWAY)
            write(values)
            portal.compose('config', '--quiet')
            start(portal, active)
        try:
            switch(changes)
        except (Exception, KeyboardInterrupt, SystemExit):
            print('Restoring the previous deployment...')
            switch(before)
            if not rollback:
                (folder / 'restored').touch()
            raise
        if rollback:
            (folder / 'restored').touch()
        print('Done:', action)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    if PROGRAM.suffix == '.zip':
        parser.add_argument('action', choices=('check', 'verify', 'apply', 'rollback'), nargs='?', default='check')
        run(parser.parse_args().action)
    else:
        parser.add_argument('output', type=Path)
        parser.add_argument('bases', nargs='+', type=Path)
        build(**vars(parser.parse_args()))
