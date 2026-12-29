"""Build and apply a portal-only file delta plus missing Verdaccio README fields."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import zipfile

PROGRAM = Path(sys.argv[0]).resolve()
NPM = Path('deploy/verdaccio/storage')
PACKAGE = r'(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*'
PORTAL = r'deploy/(?:catalog|mirror-portal)/(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_-]+\.(?:py|js|html|css)'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def encode(data):
    return (json.dumps(data, ensure_ascii=False, separators=(',', ':')) + '\n').encode()


def useful(text):
    return isinstance(text, str) and text.strip() not in ('', 'ERROR: No README data found!')


def build(base, target, output):
    files, readmes = {}, {}
    with zipfile.ZipFile(base) as old, zipfile.ZipFile(target) as new:
        a, b = [json.loads(z.read('manifest.json')) for z in (old, new)]
        require(a.keys() == b.keys(), 'Inventory changed. This patch only supports existing entries.')
        payload = {'__main__.py': PROGRAM.read_bytes(), 'portal_upgrade.py': new.read('portal_upgrade.py'),
                   'README.md': PROGRAM.with_suffix('.md').read_bytes()}
        for key in sorted(b):
            if a[key] == b[key] or key in ('__main__.py', 'README.md'):
                continue
            before, after = old.read(key), new.read(key)
            require(sha(before) == a[key] and sha(after) == b[key], 'Source corrupt: ' + key)
            if re.fullmatch('files/' + PORTAL, key):
                files[key[6:]] = a[key]
                payload[key] = after
            elif re.fullmatch('npm/' + PACKAGE + r'/package\.json', key):
                first, last = json.loads(before), json.loads(after)
                prior = first.pop('readme', '')
                doc = last.pop('readme', '')
                require(first == last, 'Package metadata changed: ' + key)
                if useful(doc) and not useful(prior):
                    readmes[last['name']] = doc
            else:
                raise ValueError('Unsupported change: ' + key)
    payload['readmes.json'] = encode(readmes)
    manifest = dict(base=base.name, target=target.name, previous=files,
                    hashes={k: sha(v) for k, v in payload.items()})
    with zipfile.ZipFile(output, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, data in payload.items():
            z.writestr(name, data)
        z.writestr('manifest.json', encode(manifest))
    Path(str(output) + '.sha256').write_bytes((sha(output.read_bytes()) + '  ' + output.name + '\n').encode())
    print(output, output.stat().st_size, 'bytes, files:', len(files), 'README:', len(readmes))


def safe(path):
    require(path.resolve() == Path.cwd() / path, 'Unsafe path: ' + str(path))
    return path


def plan(z, manifest, docs):
    changes = {}
    for name, old in manifest['previous'].items():
        require(re.fullmatch(PORTAL, name), 'Invalid patch path: ' + name)
        path = safe(Path(name))
        content = path.read_bytes()
        updated = z.read('files/' + name)
        if content != updated:
            require(sha(content) == old, 'Local modification or wrong base version: ' + name)
            changes[path] = updated
    for name, body in docs.items():
        require(re.fullmatch(PACKAGE, name) and useful(body), 'Invalid README: ' + name)
        path = safe(NPM / name / 'package.json')
        if not path.is_file():
            continue
        meta = json.loads(path.read_bytes())
        require(meta['name'] == name, 'Unexpected local package: ' + name)
        if not useful(meta.get('readme')):
            meta['readme'] = body
            changes[path] = encode(meta)
    return changes


def previous(portal, release):
    backups = sorted(p for p in portal.BACKUPS.glob('*/manifest.json') if not (p.parent / 'restored').exists())
    require(backups, 'No active backup')
    folder = backups[-1].parent
    info = json.loads(backups[-1].read_bytes())
    require(info['release'] == release, 'Only the most recent patch can be rolled back')
    changes = {}
    for name, expected in info['paths'].items():
        path = safe(Path(name))
        require(sha(path.read_bytes()) == expected, 'Changed after upgrade: ' + name)
        changes[path] = safe(folder / path).read_bytes()
    return changes, folder


def replace(path, content):
    stat = path.stat()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
    try:
        tmp.write_bytes(content)
        if hasattr(os, 'chown') and os.geteuid() == 0:
            os.chown(tmp, stat.st_uid, stat.st_gid)
        os.chmod(tmp, stat.st_mode & 0o777)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def start(portal, services):
    portal.compose('up', '-d', '--no-deps', '--no-recreate', '--pull', 'never', '--wait',
                   '--wait-timeout', '180', *services)
    for endpoint in ('catalog/health', 'updates/health'):
        portal.compose('exec', '-T', 'mirror-portal', 'curl', '-fsS', '--retry', '4',
                       '--retry-delay', '2', 'http://127.0.0.1:8080/' + endpoint)


def run(action):
    with zipfile.ZipFile(PROGRAM) as z:
        manifest = json.loads(z.read('manifest.json'))
        hashes = manifest['hashes']
        require(len(z.namelist()) == len(hashes) + 1 and set(z.namelist()) == set(hashes) | {'manifest.json'},
                'Invalid patch contents')
        for name, expected in hashes.items():
            require(sha(z.read(name)) == expected, 'Corrupt file: ' + name)
        docs = json.loads(z.read('readmes.json'))
        release = sha(z.read('manifest.json'))
        print('Verified:', manifest['base'], '->', manifest['target'], flush=True)
        if action == 'verify':
            return
        import portal_upgrade as portal
        safe(portal.BACKUPS)
        require(safe(NPM).is_dir(), 'Run in the standard deployment root')
        running = set(portal.compose('ps', '--services', '--status', 'running', output=True).split())
        require({'mirror-portal', 'mirror-catalog', 'mirror-updates', 'verdaccio'} <= running,
                'Check deployment root, COMPOSE_PROJECT_NAME and running services')

        def pending():
            if action == 'rollback':
                return previous(portal, release)
            return plan(z, manifest, docs), None

        changes, folder = pending()
        count = sum(NPM in path.parents for path in changes)
        print('Portal files:', len(changes) - count, 'npm README:', count, flush=True)
        if action == 'check' or not changes:
            return
        services = ['mirror-updates', 'mirror-catalog']
        if count:
            services.append('verdaccio')
        original = {}
        try:
            portal.compose('stop', *services)
            changes, folder = pending()
            if not count:
                require(not any(NPM in path.parents for path in changes), 'Storage changed. Retry the patch.')
            if action == 'apply':
                folder, _ = portal.save(changes, release)
            for path, data in changes.items():
                original[path] = path.read_bytes()
                replace(path, data)
            start(portal, services)
            if action == 'rollback':
                (folder / 'restored').touch()
        except (Exception, KeyboardInterrupt):
            try:
                if original:
                    portal.compose('stop', *services)
                    for path, data in reversed(list(original.items())):
                        replace(path, data)
                    if action == 'apply':
                        (folder / 'restored').touch()
            finally:
                start(portal, services)
            raise
        print('\nDone:', action)


if __name__ == '__main__':
    cli = argparse.ArgumentParser()
    if PROGRAM.suffix.lower() == '.zip':
        cli.add_argument('action', choices=('check', 'verify', 'apply', 'rollback'), nargs='?', default='check')
        run(cli.parse_args().action)
    else:
        for arg in ('base', 'target', 'output'):
            cli.add_argument(arg, type=Path)
        build(**vars(cli.parse_args()))
