"""Consume completed, anonymous package transfers. All counters belong to the Compose project."""
import os
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path
import re
import sqlite3
import threading
import time

from packaging.utils import parse_sdist_filename, parse_wheel_filename

ROOT = Path('/metrics')
NPM = Path('/mirror/npm')
PYPI = Path('/mirror/pypi')
PART = r'[A-Za-z0-9_][A-Za-z0-9_.-]*'
TARBALL = re.compile(r'/((?:@' + PART + r'/)?(' + PART + r'))/-/([^/]+)\.tgz')
counters = None


def transfer(line):
    """nginx $uri is normalized already. Do not decode or trust arbitrary paths."""
    try:
        port, sent, length, uri = line.decode('ascii').strip().split()
        if not sent.isdigit() or not int(sent) or length not in ('-', sent):
            return
        if port == '4873':
            match = TARBALL.fullmatch(uri)
            if not match:
                return
            name, stem, filename = match.groups()
            if not filename.startswith(stem + '-'):
                return
            version = filename[len(stem) + 1:]
            if not re.fullmatch(r'[0-9A-Za-z][0-9A-Za-z._+-]*', version):
                return
            path = NPM / name / (filename + '.tgz')
            kind = 'npm'
        elif port == '8080' and re.fullmatch(r'/packages/[A-Za-z0-9_.+-]+\.(whl|tar\.gz|zip)', uri):
            path = PYPI / uri.split('/')[-1]
            parse = parse_wheel_filename if path.suffix == '.whl' else parse_sdist_filename
            name, version, *_ = parse(path.name)
            kind = 'python'
        else:
            return
        if length == '-' and (path.is_symlink() or path.stat().st_size != int(sent)):
            return
        return kind, name, str(version)
    except (ValueError, OSError):
        return


def consume(root):
    events = root / 'events'
    events.mkdir(exist_ok=True)
    # nginx workers may create and append spool files, never browse the directory.
    if events.stat().st_mode & 0o777 != 0o733:
        events.chmod(0o733)
    with closing(sqlite3.connect(root / 'counts.sqlite3')) as db:
        db.execute('CREATE TABLE IF NOT EXISTS totals (kind TEXT, name TEXT, version TEXT, '
                   'n INTEGER, PRIMARY KEY(kind,name,version))')
        db.execute('CREATE TABLE IF NOT EXISTS offsets (bucket TEXT PRIMARY KEY, pos INTEGER)')
        for path in sorted(events.glob('*.log')):
            if not path.stem.isdigit() or path.is_symlink():
                continue
            with db, path.open('rb') as stream:
                db.execute('BEGIN IMMEDIATE')
                row = db.execute('SELECT pos FROM offsets WHERE bucket=?', (path.name,)).fetchone()
                previous = row[0] if row else 0
                stream.seek(previous)
                batch = Counter()
                while True:
                    line = stream.readline()
                    if not line.endswith(b'\n'):
                        stream.seek(-len(line), os.SEEK_CUR)
                        break
                    item = transfer(line)
                    if item:
                        batch[item] += 1
                pos = stream.tell()
                if pos != previous:
                    db.executemany('INSERT INTO totals VALUES(?,?,?,?) ON CONFLICT(kind,name,version) '
                                   'DO UPDATE SET n=n+excluded.n', [(*k, n) for k, n in batch.items()])
                    db.execute('INSERT OR REPLACE INTO offsets VALUES(?,?)', (path.name, pos))
            # Files are selected by the time the response ends, in 100-second buckets.
            if int(path.stem) + 2 < int(time.time() // 100) and path.stat().st_size == pos:
                path.unlink()
        with db:
            for (name,) in db.execute('SELECT bucket FROM offsets').fetchall():
                if not (events / name).exists():
                    db.execute('DELETE FROM offsets WHERE bucket=?', (name,))
        counts = defaultdict(dict)
        for kind, name, version, n in db.execute('SELECT kind,name,version,n FROM totals'):
            counts[kind, name][version] = n
        return dict(counts)


def watch():
    global counters
    while True:
        try:
            counters = consume(ROOT)
        except (OSError, sqlite3.Error) as exc:
            counters = None
            print('Download counters unavailable:', type(exc).__name__, flush=True)
        time.sleep(3)


def start():
    if ROOT.is_dir():
        threading.Thread(target=watch, daemon=True).start()


def annotated(data):
    counts = counters
    if counts is None:
        return data
    items = []
    for row in data['items']:
        kind = 'npm' if row['kind'] == 'dsh' else row['kind']
        releases = counts.get((kind, row['name']), {})
        versions = [dict(v, downloads=releases.get(v['version'], 0)) for v in row['versions']]
        items.append(dict(row, downloads=sum(releases.values()), versions=versions))
    return dict(data, items=items, counting=True)
