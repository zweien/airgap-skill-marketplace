"""Dependency requests and authenticated offline import, separate from the public catalog."""
import hashlib
import json
import os
import secrets
import sqlite3
import tempfile
import threading
import time
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from catalog import NPM, PYPI
from dependency_bundle import MAX_ARCHIVE, Invalid, artifacts, install, require, spec, unpack

STATE = Path('/state')
LOCK = threading.Lock()


def connect():
    db = sqlite3.connect(STATE / 'requests.sqlite3', timeout=15)
    db.row_factory = sqlite3.Row
    return db


def initialize():
    STATE.mkdir(parents=True, exist_ok=True)
    key = STATE / 'admin.key'
    if not key.exists():
        with key.open('x') as f:
            key.chmod(0o600)
            f.write(secrets.token_urlsafe(32) + '\n')
    if len(key.read_text().strip()) < 32:
        raise RuntimeError('Invalid admin.key')
    with closing(connect()) as db:
        db.executescript("""
        CREATE TABLE IF NOT EXISTS requests(
            id INTEGER PRIMARY KEY, kind TEXT, name TEXT, version TEXT, reason TEXT,
            created INTEGER, status TEXT DEFAULT 'pending', batch TEXT, votes INTEGER DEFAULT 1);
        CREATE UNIQUE INDEX IF NOT EXISTS unique_open ON requests(kind,name,version)
            WHERE status IN ('pending','exported');
        CREATE TABLE IF NOT EXISTS batches(id TEXT PRIMARY KEY, manifest TEXT, created INTEGER, imported INTEGER);
        CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY, created INTEGER, batch TEXT,
            action TEXT, message TEXT, checksum TEXT);
        """)


def event(db, batch, action, message, checksum=''):
    db.execute('INSERT INTO events(created,batch,action,message,checksum) VALUES (?,?,?,?,?)',
               (int(time.time()), batch, action, message, checksum))


def submit(db, body):
    row = spec(body)
    reason = str(body.get('reason', '')).strip()
    require(len(reason) <= 200, '用途最多 200 字。')
    db.execute('BEGIN IMMEDIATE')
    old = db.execute("SELECT id FROM requests WHERE kind=? AND name=? AND version=? "
                     "AND status IN ('pending','exported')", tuple(row.values())).fetchone()
    if old:
        db.execute('UPDATE requests SET votes=votes+1 WHERE id=?', (old['id'],))
        return dict(id=old['id'], merged=True)
    require(db.execute("SELECT COUNT(*) FROM requests WHERE status='pending'").fetchone()[0] < 5000,
            '待处理申请过多，请联系管理员。')
    result = db.execute('INSERT INTO requests(kind,name,version,reason,created) VALUES (?,?,?,?,?)',
                        (*row.values(), reason, int(time.time())))
    return dict(id=result.lastrowid, merged=False)


def export(db, ids):
    require(isinstance(ids, list) and 0 < len(ids) <= 100 and all(type(i) is int for i in ids),
            '每批请选择 1 至 100 项。')
    db.execute('BEGIN IMMEDIATE')
    rows = db.execute("SELECT id,kind,name,version FROM requests WHERE status='pending' AND id IN ("
                      + ','.join('?' for _ in ids) + ') ORDER BY id', ids).fetchall()
    require(len(rows) == len(ids), '申请状态已变化，请刷新。')
    require(len({(r['kind'], r['name']) for r in rows}) == len(ids), '同一包的不同版本请分批导出。')
    batch = time.strftime('%Y%m%d-%H%M%S', time.gmtime()) + '-' + secrets.token_hex(4)
    result = dict(format='idrl-deps-v1', batch=batch,
                  items=[spec(dict(row)) for row in rows])
    db.execute('INSERT INTO batches(id,manifest,created) VALUES (?,?,?)',
               (batch, json.dumps(result), int(time.time())))
    db.executemany("UPDATE requests SET batch=?,status='exported' WHERE id=?", [(batch, i) for i in ids])
    event(db, batch, '导出', f'{len(ids)} 项申请')
    return result


def dashboard(db):
    return dict(requests=[dict(r) for r in db.execute(
        "SELECT * FROM requests WHERE status IN ('pending','exported') ORDER BY id DESC")],
        history=[dict(r) for r in db.execute('SELECT * FROM events ORDER BY id DESC LIMIT 100')])


def withdraw(db, batch):
    db.execute('BEGIN IMMEDIATE')
    changed = db.execute("UPDATE requests SET batch=NULL,status='pending' WHERE batch=? AND status='exported'",
                         (batch,)).rowcount
    require(changed, '当前批次已导入或已撤回。')
    db.execute('DELETE FROM batches WHERE id=? AND imported IS NULL', (batch,))
    event(db, batch, '撤回', f'{changed} 项已退回待处理列表')
    return {}


def read_upload(stream, length, dest, expected):
    require(0 < length <= MAX_ARCHIVE, '请选择小于 2 GiB 的申请增量包。')
    h = hashlib.sha256()
    with dest.open('xb') as f:
        while length:
            block = stream.read(min(length, 1024 * 1024))
            require(block, '上传中断。')
            h.update(block)
            f.write(block)
            length -= len(block)
    require(h.hexdigest() == expected, 'SHA-256 校验失败，请检查包和校验文件是否配套。')


def process(db, archive, checksum, apply=False):
    with tempfile.TemporaryDirectory(dir=STATE) as folder:
        work = Path(folder)
        manifest = unpack(archive, work)
        require(isinstance(manifest, dict), '缺少批次。')
        batch = str(manifest.get('batch', ''))
        row = db.execute('SELECT * FROM batches WHERE id=?', (batch,)).fetchone()
        require(row and json.loads(row['manifest']) == manifest, '清单与本站已导出的批次不一致。')
        require(not row['imported'], '该批次已经导入，无需重复操作。')
        plan, result = artifacts(work, NPM, PYPI, manifest)
        if apply:
            db.execute('BEGIN IMMEDIATE')
            require(db.execute('SELECT id FROM batches WHERE id=? AND imported IS NULL', (batch,)).fetchone(),
                    '该批次已失效，请重新下载清单。')
            install(plan, work)
            db.execute("UPDATE requests SET status='done' WHERE batch=?", (batch,))
            db.execute('UPDATE batches SET imported=? WHERE id=?', (int(time.time()), batch))
            names = '、'.join(item['name'] for item in manifest['items'])
            event(db, batch, '导入完成', f"{names} · 共 {result['total']} 个文件，新增 {result['added']} 个", checksum)
            db.commit()
        return dict(batch=batch, checksum=checksum, **result)


def import_action(db, stream, length, checksum, apply):
    require(len(checksum) == 64 and all(c in '0123456789abcdef' for c in checksum), '需要配套的 SHA-256 文件。')
    require(LOCK.acquire(blocking=False), '已有更新在处理，请稍后重试。')
    pending = STATE / 'pending.tar.gz'
    try:
        with tempfile.TemporaryDirectory(dir=STATE) as folder:
            incoming = Path(folder) / 'incoming.tar.gz'
            if apply:
                require(pending.is_file(), '请先上传并检查增量包。')
                with pending.open('rb') as stream:
                    read_upload(stream, pending.stat().st_size, incoming, checksum)
            else:
                read_upload(stream, length, incoming, checksum)
            result = process(db, incoming, checksum, apply)
            if apply:
                pending.unlink(missing_ok=True)
            else:
                os.replace(incoming, pending)
            return result
    except Exception as exc:
        db.rollback()
        message = str(exc) if isinstance(exc, Invalid) else '无法处理增量包，请检查格式、权限和磁盘空间。'
        with db:
            event(db, '', '导入失败' if apply else '检查失败', message, checksum)
        if not isinstance(exc, Invalid):
            print('Update error:', type(exc).__name__, flush=True)
        raise Invalid(message) from exc
    finally:
        LOCK.release()


class Updates(BaseHTTPRequestHandler):
    def reply(self, status, data):
        raw = json.dumps(data, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.path == '/updates/health':
            return self.reply(200, {'ready': True})
        return self.reply(404, {})

    def do_POST(self):
        self.connection.settimeout(120)
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if self.path != '/updates/request':
                token = self.headers.get('Authorization', '').encode()
                expected = b'Bearer ' + (STATE / 'admin.key').read_bytes().strip()
                if len(expected) < 39 or not secrets.compare_digest(token, expected):
                    return self.reply(401, {'error': '管理密钥无效，请重新登录。'})
            with closing(connect()) as db, db:
                if self.path == '/updates/inspect':
                    result = import_action(db, self.rfile, length, self.headers.get('X-Checksum', ''), False)
                else:
                    require(self.headers.get_content_type() == 'application/json' and 0 < length <= 8192,
                            '请求格式不正确。')
                    data = json.loads(self.rfile.read(length))
                    require(isinstance(data, dict), '请求格式不正确。')
                    if self.path == '/updates/request':
                        result = submit(db, data)
                    elif self.path == '/updates/list':
                        result = dashboard(db)
                    elif self.path == '/updates/export':
                        result = export(db, data.get('ids'))
                    elif self.path == '/updates/download':
                        row = db.execute('SELECT manifest FROM batches WHERE id=?', (data['batch'],)).fetchone()
                        require(row, '批次不存在。')
                        result = json.loads(row[0])
                    elif self.path == '/updates/withdraw':
                        result = withdraw(db, data['batch'])
                    elif self.path == '/updates/reject':
                        db.execute('BEGIN IMMEDIATE')
                        row = db.execute("SELECT * FROM requests WHERE id=? AND status='pending'", (data['id'],)).fetchone()
                        require(row, '仅待处理申请可以退回。')
                        db.execute("UPDATE requests SET status='rejected' WHERE id=?", (row['id'],))
                        event(db, '', '退回', f"#{row['id']} {row['name']} {row['version']}")
                        result = {}
                    elif self.path == '/updates/apply':
                        result = import_action(db, None, 0, data['checksum'], True)
                    else:
                        return self.reply(404, {})
            self.reply(200, result)
        except Invalid as exc:
            self.reply(400, dict(error=str(exc)))
        except (KeyError, TypeError, ValueError):
            self.reply(400, dict(error='请检查输入格式。'))
        except (BrokenPipeError, ConnectionResetError):
            return
        except (OSError, sqlite3.Error) as exc:
            print('Storage error:', type(exc).__name__, flush=True)
            self.reply(503, dict(error='更新服务暂不可用，请检查存储权限和可用空间。'))


if __name__ == '__main__':
    os.umask(0o077)
    initialize()
    os.umask(0o022)
    ThreadingHTTPServer(('0.0.0.0', 8092), Updates).serve_forever()
