"""Validate request-specific offline archives without extracting user-chosen paths."""
import base64
import hashlib
import json
import os
import re
import shutil
import tarfile
import tempfile
from pathlib import Path

from packaging.utils import canonicalize_name
from packaging.version import Version

from catalog import NAME, VERSION, distribution, version_key

NPM_NAME = r'(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*'
NPM_VERSION = r'\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?'
MAX_ARCHIVE = 2 * 1024**3


class Invalid(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Invalid(message)


def spec(item):
    kind, name, version = (str(item.get(k, '')).strip() for k in ('kind', 'name', 'version'))
    require(kind in ('npm', 'python'), '请选择 npm 或 Python。')
    require(len(name) <= 214 and len(version) <= 60, '包名或版本号过长。')
    if kind == 'npm':
        require(re.fullmatch(NPM_NAME, name) and name not in ('node_modules', 'favicon.ico', 'htpasswd'),
                '请输入小写 npm 包名，可包含 @scope/ 前缀。')
        require(not version or re.fullmatch(NPM_VERSION, version), '请输入准确版本，如 1.2.3，或留空。')
    else:
        require(re.fullmatch(NAME, name) and name[0].isalnum() and name[-1].isalnum(), '请填写有效的 Python 包名。')
        name = canonicalize_name(name)
        if version:
            require(re.fullmatch(VERSION, version), '请输入准确的 Python 版本号。')
            try:
                version = str(Version(version))
            except ValueError:
                raise Invalid('请输入准确版本，如 2.1.0，或留空。')
    return dict(kind=kind, name=name, version=version)


def digest(path, algorithm='sha256'):
    h = hashlib.new(algorithm)
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return h


def unpack(archive, work):
    size = 0
    with tarfile.open(archive, 'r|gz') as tar:
        for count, member in enumerate(tar):
            require(count < 30000, '文件数量超过上限。')
            name = member.name.removeprefix('./').rstrip('/')
            require(len(name) < 500 and all(p not in ('', '.', '..') for p in name.split('/'))
                    and '\\' not in name, '归档包含无效路径。')
            if member.isdir():
                continue
            require(member.isfile() and not member.issparse(), '仅支持普通文件。')
            npm = re.fullmatch(r'npm/(' + NPM_NAME + r')/(package\.json|[a-zA-Z0-9+._-]+\.tgz)', name)
            wheel = re.fullmatch(r'python/[a-zA-Z0-9+._-]+\.whl', name)
            require(name == 'requests.json' or npm or wheel, '归档包含不支持的文件。')
            size += member.size
            require(0 < member.size <= 1024**3 and size <= MAX_ARCHIVE * 3, '文件为空或超出大小限制。')
            if name.endswith('.json'):
                require(member.size <= (128 * 1024**2 if npm else 256 * 1024), '元数据过大。')
            target = work / name
            require(not target.exists(), '重复文件。')
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open('xb') as out:
                shutil.copyfileobj(tar.extractfile(member), out, 1024 * 1024)
    require((work / 'requests.json').is_file(), '缺少申请清单，请使用申请打包工具。')
    return json.loads((work / 'requests.json').read_bytes())


def safe_target(root, relative):
    target = root / relative
    require(target.resolve() == root.resolve() / relative and not target.is_symlink(),
            '存储目录存在链接，已中止。')
    return target


def artifacts(work, npm, pypi, batch):
    """Plan additive changes. Only metadata can change at an existing path."""
    plan, included = [], set()
    count = 0

    def add(source, destination):
        if destination.exists():
            require(digest(source).digest() == digest(destination).digest(),
                    f'{destination.name} 与已有版本内容冲突，未覆盖。')
            return
        plan.append((source, destination))

    for pkg in sorted({f.parent for f in (work / 'npm').rglob('*') if f.is_file()}):
        name = pkg.relative_to(work / 'npm').as_posix()
        require(re.fullmatch(NPM_NAME, name) and name != 'htpasswd', '无效的 npm 路径。')
        tarballs = list(pkg.glob('*.tgz'))
        if not tarballs:
            continue
        data = json.loads((pkg / 'package.json').read_bytes())
        require(data.get('name') == name, 'npm 包名与路径不匹配。')
        path = safe_target(npm, name + '/package.json')
        merged = json.loads(path.read_bytes()) if path.exists() else dict(
            name=name, _id=name, versions={}, time={}, users={}, _uplinks={}, _distfiles={},
            _attachments={}, **{'dist-tags': {}})
        require(merged.get('name') == name, '本地 npm 元数据不一致。')
        tags = merged.setdefault('dist-tags', {})
        versions = set()
        for file in tarballs:
            prefix = name.split('/')[-1] + '-'
            v = file.name[len(prefix):-4]
            require(file.name.startswith(prefix) and re.fullmatch(NPM_VERSION, v), 'npm 文件名无效。')
            entry = data['versions'][v]
            require(entry['name'] == name and entry['version'] == v, 'npm 版本元数据不符。')
            dist = entry['dist']
            integrity = dist.get('integrity', '')
            if integrity:
                algo, expected = integrity.split('-', 1)
                require(algo in ('sha512', 'sha384', 'sha256', 'sha1') and
                        base64.b64encode(digest(file, algo).digest()).decode() == expected,
                        f'{file.name} 完整性校验失败。')
            sha = digest(file, 'sha1').hexdigest()
            require(sha == dist.get('shasum'), f'{file.name} 文件摘要不匹配。')
            add(file, safe_target(npm, name + '/' + file.name))
            if not (path.parent / file.name).exists() or v not in merged['versions']:
                merged['versions'][v] = entry
                merged.setdefault('_attachments', {})[file.name] = {'shasum': sha}
                if v in data.get('time', {}):
                    merged.setdefault('time', {})[v] = data['time'][v]
            versions.add(v)
            included.add(('npm', name, v))
            count += 1
        latest = tags.get('latest', '')
        if not re.fullmatch(NPM_VERSION, latest) or not (path.parent / (prefix + latest + '.tgz')).exists():
            latest = ''
        tags['latest'] = max(versions | ({latest} if latest else set()), key=version_key)
        if not merged.get('readme') and isinstance(data.get('readme'), str) and data['readme']:
            merged['readme'] = data['readme']
        if not path.exists() or merged != json.loads(path.read_bytes()):
            meta = pkg / 'merged.json'
            meta.write_text(json.dumps(merged, ensure_ascii=False), encoding='utf8')
            plan.append((meta, path))

    for file in (work / 'python').glob('*.whl'):
        name, v, *_ = distribution(file, (file.stat().st_mtime_ns, file.stat().st_size))
        included.add(('python', name, v))
        add(file, safe_target(pypi, file.name))
        count += 1

    for req in batch['items']:
        kind, name, version = req['kind'], req['name'], req['version']
        require(any(k == kind and n == name and (not version or v == version or
                    (kind == 'python' and Version(v) == Version(version))) for k, n, v in included),
                f'未包含申请项 {name} {version}。')
    return plan, dict(total=count, added=sum(p.name != 'package.json' for _, p in plan),
                      packages=sorted(f'{k} · {n}  {v}' for k, n, v in included))


def replace(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as temp:
        stage = Path(temp.name)
    try:
        shutil.copyfile(source, stage)
        if target.exists():
            stat = target.stat()
            os.chown(stage, stat.st_uid, stat.st_gid)
        os.chmod(stage, 0o644)
        os.replace(stage, target)
    finally:
        stage.unlink(missing_ok=True)


def install(plan, work):
    changes = []
    try:
        for index, (source, target) in enumerate(plan):
            backup = None
            if target.exists():
                require(target.name == 'package.json', '文件在导入期间已发生变化。')
                backup = work / f'original-{index}'
                shutil.copyfile(target, backup)
            replace(source, target)
            changes.append((target, backup))
    except Exception:
        for target, backup in reversed(changes):
            if backup:
                replace(backup, target)
            else:
                target.unlink(missing_ok=True)
        raise
