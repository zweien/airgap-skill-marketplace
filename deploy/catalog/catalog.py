"""Read-only mirror catalog. Runs in the existing pypiserver image."""
import functools
import json
import os
import re
import threading
import time
import zipfile
from collections import defaultdict
from datetime import datetime
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit
from urllib.request import urlopen

from packaging.utils import parse_wheel_filename, parse_sdist_filename
from packaging.version import Version
import downloads

NPM = Path('/mirror/npm')
PYPI = Path('/mirror/pypi')
DSH = Path('/mirror/dsh/index.json')
HUB = os.getenv('SKILLHUB_INTERNAL_URL', 'http://server:8080').rstrip('/')
NAME = r'[A-Za-z0-9_][A-Za-z0-9_.-]*'
VERSION = r'[0-9A-Za-z][0-9A-Za-z._+-]*'
COORD = NAME + '/' + NAME


def stamp(path):
    stat = path.stat()
    return stat.st_mtime_ns, stat.st_size


def record(kind, name, title, summary, versions, updated, **extra):
    return dict(kind=kind, name=name, title=title or name, summary=(summary or '').strip()[:2400],
                versions=versions, updated=int(updated), **extra)


def version_key(v):
    try:
        parsed = Version(v)
        return not parsed.is_prerelease, parsed
    except ValueError:
        return False, Version('0')


@functools.lru_cache(maxsize=6000)
def npm_entry(path, name, revision, archives):
    data = json.loads(path.read_bytes())
    if data.get('name') != name:
        return None
    files = dict(archives)
    versions = {}
    for v, meta in data.get('versions', {}).items():
        if not re.fullmatch(VERSION, v):
            continue
        filename = urlsplit(meta.get('dist', {}).get('tarball', '')).path.split('/')[-1]
        if filename not in files:
            filename = name.split('/')[-1] + '-' + v + '.tgz'
        if filename in files:
            versions[v] = dict(version=v, dependencies=list((meta.get('dependencies') or {}).keys()),
                               runtime=(meta.get('engines') or {}).get('node'), updated=files[filename])
    if not versions:
        return None
    latest = data.get('dist-tags', {}).get('latest')
    ordered = sorted(versions, key=lambda v: (v == latest, version_key(v)), reverse=True)
    info = data['versions'][ordered[0]]
    return record('npm', name, name, info.get('description'), [versions[v] for v in ordered],
                  max(d['updated'] for d in versions.values()), keywords=info.get('keywords') or [])


def npm_rows():
    for mask in ('*/package.json', '@*/*/package.json'):
        for path in NPM.glob(mask):
            name = path.parent.relative_to(NPM).as_posix()
            if not re.fullmatch('(?:@' + NAME + '/)?' + NAME, name):
                continue
            try:
                archives = tuple(sorted((f.name, f.stat().st_mtime) for f in path.parent.glob('*.tgz')
                                        if not f.is_symlink() and f.stat().st_size))
                if archives and not path.is_symlink():
                    item = npm_entry(path, name, stamp(path), archives)
                    if item:
                        yield item
            except (OSError, ValueError, TypeError, AttributeError) as exc:
                print('Skipping npm package', name, type(exc).__name__, flush=True)


def wheel_metadata(path):
    with zipfile.ZipFile(path) as wheel:
        info = next(i for i in wheel.infolist() if i.filename.endswith('.dist-info/METADATA'))
        if info.file_size > 4_000_000:
            raise ValueError('Oversized wheel metadata')
        return BytesParser().parsebytes(wheel.read(info), headersonly=True)


def python_description(name, version):
    # Only read matching regular files from the local mirror, never a client-supplied path.
    for path in sorted(PYPI.glob('*.whl')):
        if path.is_symlink() or not path.is_file():
            continue
        try:
            package, release, *_ = parse_wheel_filename(path.name)
            if package != name or str(release) != version:
                continue
            meta = wheel_metadata(path)
            body = (meta.get_payload(decode=True) or b'').decode('utf-8', 'replace').strip()
            text = body or str(meta.get('Description') or '').strip()
            if text:
                return text[:131072] + ('\n…（说明已截取）' if len(text) > 131072 else '')
        except (OSError, ValueError, StopIteration, zipfile.BadZipFile, RuntimeError):
            continue
    return ''


@functools.lru_cache(maxsize=5000)
def distribution(path, revision):
    if path.suffix != '.whl':
        name, v = parse_sdist_filename(path.name)
        return name, str(v), '源码包', '', [], ''
    name, v, _, tags = parse_wheel_filename(path.name)
    meta = wheel_metadata(path)
    deps = [d for d in meta.get_all('Requires-Dist', []) if 'extra ==' not in d]
    return (name, str(v), ', '.join(sorted(map(str, tags))), str(meta.get('Summary', '')),
            deps, str(meta.get('Requires-Python', '')))


def python_rows():
    groups = defaultdict(dict)
    for path in sorted(PYPI.iterdir()):
        if not path.name.endswith(('.whl', '.zip', '.tar.gz')) or path.is_symlink():
            continue
        try:
            revision = stamp(path)
            if not revision[1]:
                continue
            name, v, tag, summary, deps, runtime = distribution(path, revision)
            entry = groups[name].setdefault(v, dict(version=v, platforms=[], summary=summary,
                                                    dependencies=deps, runtime=runtime, updated=0))
            entry['platforms'].append(tag)
            entry['updated'] = max(entry['updated'], int(revision[0] / 1e9))
        except (OSError, ValueError, StopIteration, zipfile.BadZipFile, RuntimeError) as exc:
            print('Skipping distribution', path.name, type(exc).__name__, flush=True)
    for name, group in groups.items():
        versions = [group[v] for v in sorted(group, key=version_key, reverse=True)]
        yield record('python', name, name, versions[0]['summary'], versions,
                     max(d['updated'] for d in versions))


def plugins(packages, document):
    available = {p['name']: {v['version']: v for v in p['versions']} for p in packages}
    rows, filtered = [], []
    for p in document['plugins']:
        name = p['name']
        versions = [v for v in p['versions'] if v['version'] in available.get(name, {})]
        if not versions:
            continue
        filtered.append(dict(p, versions=versions))
        details = [dict(available[name][v['version']], runtime=v.get('engines', {}).get('dsh'))
                   for v in versions]
        rows.append(record('dsh', name, p['title'].get('zh'), p['description'].get('zh'),
                           details, max(v['updated'] for v in details), note=p.get('intranetNote'),
                           keywords=[*p.get('keywords', []), p['title'].get('en'), p['description'].get('en')]))
    return rows, dict(document, plugins=filtered)


# Replace the complete snapshot only after a scan. No generated files in the
# web root, and no dependency on which importer wrote the mirror directories.
snapshot = None


def watch():
    global snapshot
    while True:
        errors = []
        def scan(kind, source):
            try:
                return list(source())
            except Exception as exc:
                print(kind, type(exc).__name__, flush=True)
                errors.append(kind)
                return []
        npm = scan('npm', npm_rows)
        python = scan('python', python_rows)
        try:
            dsh, index = plugins(npm, json.loads(DSH.read_bytes()))
        except Exception as exc:
            print('DSH', type(exc).__name__, flush=True)
            dsh, index = [], None
            errors.append('dsh')
        snapshot = dict(items=npm + python + dsh, errors=errors, scanned=int(time.time())), index
        time.sleep(30)


def hub(path):
    # No user headers, cookies or privileged token are forwarded to SkillHub.
    with urlopen(HUB + '/api/' + path, timeout=4) as response:
        reply = json.load(response)
    if reply.get('code') != 0 or reply.get('data') is None:
        raise ValueError('Invalid SkillHub response')
    return reply['data']


def pages(path):
    sep = '&' if '?' in path else '?'
    page = seen = 0
    while True:
        block = hub(f'{path}{sep}page={page}&size=50')
        if block['page'] != page:
            raise ValueError('Unexpected page')
        yield from block['items']
        seen += len(block['items'])
        if seen >= block['total']:
            return
        if not block['items']:
            raise ValueError('Incomplete page')
        page += 1


def published(item):
    return (item.get('visibility') == 'PUBLIC' and item.get('status') == 'PUBLISHED'
            and not item.get('yankedAt') and re.fullmatch(VERSION, item.get('version', '')))


def public_skill(data):
    v = data.get('publishedVersion') or {}
    return (data.get('visibility') == 'PUBLIC' and data.get('status') == 'ACTIVE'
            and not data.get('hidden') and data.get('resolutionMode') == 'PUBLISHED'
            and v.get('status') == 'PUBLISHED' and re.fullmatch(VERSION, v.get('version', '')))


def coordinate(data):
    return data['namespace'] + '/' + data['slug']


def timestamp(value):
    return datetime.fromisoformat(value.replace('Z', '+00:00')).timestamp() if value else 0


def count(value):
    return value if type(value) is int and value >= 0 else None


def skill_rows():
    for data in pages('web/skills'):
        name = coordinate(data)
        if public_skill(data) and re.fullmatch(COORD, name):
            v = data['publishedVersion']
            yield record('skill', name, v.get('displayName'), v.get('summary'),
                         [dict(version=v['version'])], timestamp(data['updatedAt']),
                         downloads=count(data.get('downloadCount')))


def suite(name, version=''):
    path = 'v1/suites/' + name
    data = hub(path + ('?version=' + version.replace('+', '%2B') if version else ''))
    if not (published(data) and data.get('suiteStatus') == 'ACTIVE' and data.get('available')
            and data.get('hidden') is False and coordinate(data) == name
            and (not version or data['version'] == version)):
        return None
    return record('suite', name, data['displayName'], data['summary'], [dict(version=data['version'])],
                  timestamp(data['publishedAt']), note=data.get('overview'),
                  members=[coordinate(m) for m in data['members'] if m.get('browsable') is True
                           and not m.get('blockingReason') and re.fullmatch(COORD, coordinate(m))])


def suite_rows():
    for item in pages('web/resources?resourceType=SUITE'):
        name = coordinate(item)
        if (item.get('resourceType') == 'SUITE' and item.get('visibility') == 'PUBLIC'
                and item.get('available') and re.fullmatch(COORD, name)):
            row = suite(name)
            if row:
                row['installs'] = count(item.get('installCount'))
                yield row


def detail(kind, name, version):
    if not re.fullmatch(COORD, name) or (version and not re.fullmatch(VERSION, version)):
        return None
    if kind == 'suite':
        item = suite(name, version)
        if item:
            item['versions'] = [dict(version=v['version']) for v in hub('v1/suites/' + name + '/versions')
                                if published(v)]
        return item
    if kind == 'skill':
        path = 'v1/skills/' + name
        data = hub(path)
        if not public_skill(data) or coordinate(data) != name:
            return None
        versions = [dict(version=v['version'], note=v.get('changelog'))
                    for v in pages(path + '/versions') if v.get('status') == 'PUBLISHED'
                    and v.get('downloadAvailable') and re.fullmatch(VERSION, v['version'])]
        if versions:
            v = data['publishedVersion']
            return record(kind, name, v.get('displayName'), v.get('summary'), versions, 0,
                          downloads=count(data.get('downloadCount')))


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, result):
        body = json.dumps(result, ensure_ascii=False, separators=(',', ':')).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(body)

    def do_GET(self):
        url = urlsplit(self.path)
        current = snapshot
        try:
            if url.path == '/catalog/health':
                return self.reply(200 if current else 503, {'ready': bool(current)})
            if url.path == '/catalog/packages':
                return self.reply(200, downloads.annotated(current[0])) if current else self.reply(503, {})
            if url.path == '/dsh-market/index.json':
                return self.reply(200, current[1]) if current and current[1] else self.reply(503, {})
            if url.path in ('/catalog/skill', '/catalog/suite'):
                source = skill_rows if url.path.endswith('skill') else suite_rows
                return self.reply(200, dict(items=list(source())))
            if url.path == '/catalog/description':
                args = parse_qs(url.query)
                name, version = (args.get(k, [''])[0] for k in ('name', 'version'))
                if re.fullmatch(NAME, name) and re.fullmatch(VERSION, version):
                    return self.reply(200, dict(text=python_description(name, version)))
                return self.reply(400, {})
            if url.path == '/catalog/detail':
                args = parse_qs(url.query)
                item = detail(*(args.get(k, [''])[0] for k in ('kind', 'name', 'version')))
                if item and item['versions']:
                    return self.reply(200, item)
            self.reply(404, {})
        except (BrokenPipeError, ConnectionResetError):
            return
        except HTTPError as exc:
            self.reply(404 if exc.code in (401, 403, 404) and url.path == '/catalog/detail' else 503, {})
        except (OSError, ValueError, TypeError, KeyError, AttributeError) as exc:
            print(url.path, type(exc).__name__, flush=True)
            self.reply(503, {})

    do_HEAD = do_GET


if __name__ == '__main__':
    downloads.start()
    threading.Thread(target=watch, daemon=True).start()
    ThreadingHTTPServer(('0.0.0.0', 8091), Handler).serve_forever()
