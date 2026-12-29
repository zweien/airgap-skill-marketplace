"""Build a self-contained offline update ZIP. Its installation path uses only stdlib."""
import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import sys
import tempfile
import time
import zipfile

PROGRAM = Path(sys.argv[0]).resolve()
NPM = Path('deploy/verdaccio/storage')
PYPI = Path('deploy/pypi/packages')
INDEX = Path('deploy/mirror-portal/dsh-market/index.json')
PACKAGE = r'(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*'


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def encoded(obj):
    return (json.dumps(obj, ensure_ascii=False, sort_keys=True) + '\n').encode()


def build():
    args = argparse.ArgumentParser()
    args.add_argument('--npm', type=Path, required=True)
    args.add_argument('--pypi', type=Path, required=True)
    options = args.parse_args()
    npm, pypi = options.npm.resolve(), options.pypi.resolve()
    os.chdir(Path(__file__).resolve().parents[1])
    sys.path.insert(0, str(Path('deploy/catalog').resolve()))
    import catalog
    from dependency_bundle import NPM_VERSION
    portal = runpy.run_path('online/portal-update.py')['build']()
    out = portal.with_name(portal.name.replace('idrl-portal-', 'idrl-upgrade-'))
    hashes, packages, wheels = {}, {}, {}
    with zipfile.ZipFile(out, 'x') as z:
        def add(name, data):
            require(name not in hashes, 'Duplicate entry ' + name)
            hashes[name] = digest(data)
            z.writestr(name, data, compress_type=zipfile.ZIP_STORED if name.endswith(
                ('.whl', '.tgz')) else zipfile.ZIP_DEFLATED)

        with zipfile.ZipFile(portal) as src:
            for item in src.namelist():
                if item.startswith('online/') or item == 'README.md':
                    add('portal.md' if item == 'README.md' else item, src.read(item))
                if item.endswith('.pyz'):
                    with zipfile.ZipFile(io.BytesIO(src.read(item))) as app:
                        for f in app.namelist():
                            add('portal_upgrade.py' if f == '__main__.py' else f, app.read(f))
        add('__main__.py', PROGRAM.read_bytes())
        add('README.md', Path('docs/combined-update.md').read_bytes())
        add('proxy.example', Path('deploy/nginx/skillhub-proxy.conf.example').read_bytes())
        for f in ('archive-win312.txt', 'archive-win312.md'):
            add('projects/' + f, (Path('online/projects') / f).read_bytes())

        # Only ship actual cached versions. Omit Verdaccio's local users, credentials and uplinks.
        for folder in sorted({p.parent for p in npm.rglob('*.tgz')}):
            name = folder.relative_to(npm).as_posix()
            require(re.fullmatch(PACKAGE, name) and folder.resolve() == folder, name)
            source = json.loads((folder / 'package.json').read_bytes())
            require(source['name'] == name, name)
            versions = {}
            for f in sorted(folder.glob('*.tgz')):
                prefix = name.split('/')[-1] + '-'
                v = f.name[len(prefix):-4]
                require(f.name.startswith(prefix) and re.fullmatch(NPM_VERSION, v) and not f.is_symlink(), f.name)
                entry = source['versions'][v]
                require(entry['name'] == name and entry['version'] == v, f.name)
                data, dist = f.read_bytes(), entry['dist']
                require(hashlib.sha1(data).hexdigest() == dist['shasum'], f.name)
                if dist.get('integrity'):
                    alg, val = dist['integrity'].split('-', 1)
                    require(alg in ('sha512', 'sha384', 'sha256', 'sha1') and
                            base64.b64encode(hashlib.new(alg, data).digest()).decode() == val, f.name)
                entry['dist'] = {k: dist[k] for k in ('integrity', 'shasum') if k in dist}
                entry['dist']['tarball'] = 'https://registry.npmjs.org/' + name + '/-/' + f.name
                versions[v] = entry
                add('npm/' + name + '/' + f.name, data)
            latest = source.get('dist-tags', {}).get('latest')
            if latest not in versions:
                latest = max(versions, key=catalog.version_key)
            add('npm/' + name + '/package.json', encoded(dict(name=name, versions=versions, latest=latest,
                readme=source.get('readme', ''),
                time={v: t for v, t in source.get('time', {}).items() if v in versions})))
            packages[name] = sorted(versions)

        for f in sorted(pypi.glob('*.whl')):
            require(re.fullmatch(r'[A-Za-z0-9+._-]+\.whl', f.name) and not f.is_symlink(), f.name)
            name, version, *_ = catalog.distribution(f, catalog.stamp(f))
            with zipfile.ZipFile(f) as wheel:
                require(wheel.testzip() is None, f.name)
            add('python/' + f.name, f.read_bytes())
            wheels.setdefault(name, []).append(f.name)
        require(packages and wheels, 'Missing npm or Python inventory')
        required = set(re.findall(r'--hash=sha256:([a-f0-9]{64})', Path(
            'online/projects/archive-win312.txt').read_text(encoding='utf8')))
        require(required and required <= {h for k, h in hashes.items() if k.startswith('python/')},
                'Incomplete archive project wheels')
        plugins = json.loads(INDEX.read_bytes())['plugins']
        for p in plugins:
            require(any(v['version'] in packages.get(p['name'], []) for v in p['versions']), p['name'])
        counts = dict(npm=len(packages), tgz=sum(map(len, packages.values())), python=len(wheels),
                      wheels=sum(map(len, wheels.values())), dsh=len(plugins), archive=len(required))
        add('inventory.json', encoded(dict(counts=counts, npm=packages, python=wheels)))
        z.writestr('manifest.json', encoded(hashes))
    with out.open('rb') as stream:
        check = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            check.update(block)
    Path(str(out) + '.sha256').write_bytes((check.hexdigest() + '  ' + out.name + '\n').encode())
    print(out, counts, check.hexdigest())


def target(path):
    require(Path.cwd() / path == path.resolve() and not path.is_symlink(), 'Unexpected path: ' + str(path))
    return path


def merge_index(current, incoming):
    by_name = {p['name']: p for p in current['plugins']}
    for p in incoming['plugins']:
        if p['name'] not in by_name:
            current['plugins'].append(p)
        else:
            versions = by_name[p['name']]['versions']
            known = {v['version'] for v in versions}
            versions.extend(v for v in p['versions'] if v['version'] not in known)
    categories = current.setdefault('metadata', {}).setdefault('categories', {})
    for k, v in incoming.get('metadata', {}).get('categories', {}).items():
        categories.setdefault(k, v)
    return current


def metadata(z, inventory):
    """Merge only missing versions and missing catalog records. Keep private tags and DB secrets."""
    def changed(path, data):
        if not path.exists() or json.loads(path.read_bytes()) != data:
            changes[path] = encoded(data)

    changes = {}
    for name, versions in inventory['npm'].items():
        require(re.fullmatch(PACKAGE, name), name)
        path = target(NPM / name / 'package.json')
        source = json.loads(z.read('npm/' + name + '/package.json'))
        local = json.loads(path.read_bytes()) if path.exists() else dict(
            name=name, _id=name, versions={}, users={}, _uplinks={}, _distfiles={})
        require(local['name'] == name, 'Unexpected local package: ' + name)
        prefix = name.split('/')[-1] + '-'
        for v in versions:
            filename = prefix + v + '.tgz'
            entry = source['versions'][v]
            old = local['versions'].get(v)
            if old and (path.parent / filename).is_file():
                require(old.get('dist', {}).get('shasum') in (None, entry['dist']['shasum']),
                        'Local npm metadata conflict: ' + filename)
                continue
            local['versions'][v] = entry
            local.setdefault('_attachments', {})[filename] = {'shasum': entry['dist']['shasum']}
            if v in source['time']:
                local.setdefault('time', {})[v] = source['time'][v]
        tags = local.setdefault('dist-tags', {})
        latest = tags.get('latest', '')
        if latest not in versions and not (latest in local['versions'] and
                re.fullmatch(r'[a-zA-Z0-9+._-]+', latest) and (path.parent / (prefix + latest + '.tgz')).is_file()):
            tags['latest'] = source['latest']
        if not local.get('readme') and source.get('readme'):
            local['readme'] = source['readme']
        changed(path, local)
    db = target(NPM / '.verdaccio-db.json')
    state = json.loads(db.read_bytes())
    listing = state.setdefault('list', [])
    listing.extend(sorted(set(inventory['npm']) - set(listing)))
    changed(db, state)
    if target(INDEX).exists():
        changed(INDEX, merge_index(json.loads(INDEX.read_bytes()), json.loads(z.read('files/' + INDEX.as_posix()))))
    return changes


def plan(z, hashes, inventory):
    files = {}
    for name, sha in hashes.items():
        if name.startswith('npm/') and name.endswith('.tgz'):
            require(re.fullmatch('npm/' + PACKAGE + r'/[a-zA-Z0-9+._-]+\.tgz', name), name)
            path = target(NPM / name[4:])
        elif name.startswith('python/'):
            require(re.fullmatch(r'python/[a-zA-Z0-9+._-]+\.whl', name), name)
            path = target(PYPI / name[7:])
        else:
            continue
        if path.exists():
            require(digest(path.read_bytes()) == sha, 'Conflict, refusing to overwrite: ' + str(path))
        else:
            files[path] = name
    return files, metadata(z, inventory)


def put(path, data):
    # Keep storage ownership, especially Verdaccio's UID on Linux.
    if not path.parent.exists():
        parent = path.parent
        missing = []
        while not parent.exists():
            missing.append(parent)
            parent = parent.parent
        for folder in reversed(missing):
            folder.mkdir(mode=0o755)
            if hasattr(os, 'chown') and os.geteuid() == 0:
                st = folder.parent.stat()
                os.chown(folder, st.st_uid, st.st_gid)
    owner = path.stat() if path.exists() else path.parent.stat()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
    try:
        tmp.write_bytes(data)
        if hasattr(os, 'chown') and os.geteuid() == 0:
            os.chown(tmp, owner.st_uid, owner.st_gid)
        os.chmod(tmp, owner.st_mode & 0o777 if path.exists() else 0o644)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def install(z, files, changes):
    backup = Path(tempfile.mkdtemp(prefix='inventory-', dir='backups'))
    modified = []
    print('Inventory backup:', backup, flush=True)
    for path in changes:
        if path.exists():
            copy = backup / path
            copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, copy)
    (backup / 'paths.json').write_bytes(encoded([str(p) for p in [*files, *changes]]))
    try:
        for path, entry in files.items():
            require(not path.exists(), 'Concurrent change: ' + str(path))
            put(path, z.read(entry))
            modified.append(path)
        for path, data in changes.items():
            put(path, data)
            modified.append(path)
    except (Exception, KeyboardInterrupt):
        for path in reversed(modified):
            prior = backup / path
            if prior.is_file():
                put(path, prior.read_bytes())
            else:
                path.unlink(missing_ok=True)
        raise


def run():
    args = argparse.ArgumentParser()
    args.add_argument('action', nargs='?', default='check', choices=('check', 'apply', 'rollback', 'verify'))
    action = args.parse_args().action
    with zipfile.ZipFile(PROGRAM) as z:
        manifest = z.read('manifest.json')
        hashes = json.loads(manifest)
        require(len(z.namelist()) == len(hashes) + 1 and set(z.namelist()) == set(hashes) | {'manifest.json'},
                'Invalid archive inventory')
        for entry, sha in hashes.items():
            require(digest(z.read(entry)) == sha, 'Checksum mismatch: ' + entry)
        inventory = json.loads(z.read('inventory.json'))
        print('Verified', inventory['counts'], flush=True)
        if action == 'verify':
            return
        import portal_upgrade as portal
        release = digest(manifest)
        if action in ('rollback', 'check'):
            portal.run(release)
            if action == 'rollback':
                return
        else:
            portal.planned()
            portal.compose('config', '--quiet')
        running = set(portal.compose('ps', '--status', 'running', '--services', output=True).split())
        require({'mirror-portal', 'verdaccio', 'pypiserver'} <= running, 'Check running services and COMPOSE_PROJECT_NAME')
        for folder in (NPM, PYPI):
            require(target(folder).is_dir(), 'Missing standard storage: ' + str(folder))
        files, changes = plan(z, hashes, inventory)
        size = sum(z.getinfo(k).file_size for k in files.values())
        print('New files:', len(files), 'Metadata changes:', len(changes), 'Bytes:', size, flush=True)
        if action == 'check':
            return
        if files or changes:
            require(shutil.disk_usage('.').free > size + 128 * 1024**2, 'Not enough space')
            target(Path('backups')).mkdir(exist_ok=True)
            services = [s for s in ('mirror-updates', 'verdaccio') if s in running]
            try:
                portal.compose('stop', *services)
                # Verdaccio can flush its database as it stops. Re-read before merging.
                files, changes = plan(z, hashes, inventory)
                install(z, files, changes)
            finally:
                portal.compose('start', *services)
        portal.run(release)
        portal.compose('up', '-d', '--no-deps', '--pull', 'never', '--no-recreate',
                       '--wait', '--wait-timeout', '180', 'verdaccio', 'pypiserver', 'mirror-portal',
                       'mirror-catalog', 'mirror-updates')
        print('Upgrade complete. Existing SkillHub and portal request data retained.')


if __name__ == '__main__':
    if PROGRAM.suffix.lower() == '.zip':
        run()
    else:
        build()
