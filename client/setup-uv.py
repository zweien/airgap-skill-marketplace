"""Install pinned uv and uvx from the intranet mirror. No pip, admin rights or public fallback."""
import argparse
import hashlib
import json
from html.parser import HTMLParser
import os
from pathlib import Path
import platform
import re
import ssl
import subprocess
import sys
import tempfile
from urllib.parse import urljoin, urlsplit
from urllib.request import build_opener, HTTPRedirectHandler, HTTPSHandler
import zipfile

VERSION = '0.12.24'
WHEELS = {
    'Windows': ('uv-0.12.24-py3-none-win_amd64.whl',
                '83f5dbd2389eb6f998e195faf7efb83199a3df825d4ec954b4d6e45f286ee52d'),
    'Linux': ('uv-0.12.24-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl',
              'e47005957dca320272ad68960b591b854b6bf0c3288368efb096d9ccd06b8404')
}


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls = []

    def handle_starttag(self, tag, attrs):
        if tag == 'a' and dict(attrs).get('href'):
            self.urls.append(dict(attrs)['href'])


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def download(index, name, ca):
    page = index.rstrip('/') + '/uv/'
    base = urlsplit(page)
    if base.scheme not in ('http', 'https') or not base.hostname or base.username or base.query or base.fragment:
        raise SystemExit('Expected an intranet index URL ending in /simple/')
    client = build_opener(NoRedirect(), HTTPSHandler(context=ssl.create_default_context(cafile=ca)))
    links = Links()
    with client.open(page, timeout=30) as r:
        links.feed(r.read(2_000_000).decode('utf-8'))
    for link in links.urls:
        url = urlsplit(urljoin(page, link))
        if (url.scheme, url.netloc) == (base.scheme, base.netloc) and url.path.endswith('/' + name):
            with client.open(url._replace(fragment='').geturl(), timeout=120) as r:
                return r.read(32 * 1024**2)
    raise SystemExit('Missing matching wheel on this mirror: ' + name)


BEGIN = '# >>> IDRL uv >>>'
END = '# <<< IDRL uv <<<'
OVERRIDES = ('UV_INDEX', 'UV_DEFAULT_INDEX', 'UV_INDEX_URL', 'UV_EXTRA_INDEX_URL', 'UV_NO_INDEX',
             'UV_PYTHON_INSTALL_MIRROR', 'UV_PYTHON_DOWNLOADS', 'UV_OFFLINE', 'UV_CONFIG_FILE',
             'UV_NO_CONFIG', 'UV_PYTHON_DOWNLOADS_JSON_URL', 'UV_PYTHON', 'UV_PROJECT_ENVIRONMENT')


def endpoint(url):
    parsed = urlsplit(url)
    if (parsed.scheme not in ('http', 'https') or not parsed.hostname or parsed.username is not None
            or parsed.query or parsed.fragment or any(c.isspace() for c in url)):
        raise SystemExit('Expected an HTTP(S) mirror URL without credentials, query or fragment.')
    return url.rstrip('/')


def original(path):
    if path.is_symlink():
        raise SystemExit('Refusing to replace a symbolic link: ' + str(path))
    return path.read_bytes() if path.exists() else None


def unmarked(text):
    if BEGIN not in text and END not in text:
        return text
    if text.count(BEGIN) != 1 or text.count(END) != 1 or text.index(BEGIN) > text.index(END):
        raise SystemExit('Check the existing IDRL uv markers before retrying.')
    pattern = r'(?ms)^' + re.escape(BEGIN) + r'\r?\n.*?^' + re.escape(END) + r'(?:\r?\n|$)'
    clean, found = re.subn(pattern, '', text)
    if found != 1:
        raise SystemExit('Invalid IDRL uv marker layout.')
    return clean


def user_config(path, old, index, mirror):
    existing = unmarked((old or b'').decode('utf-8-sig'))
    # Preserve unrelated settings byte-for-byte. Never silently combine independent sources.
    keys = ('index', 'index-url', 'extra-index-url', 'no-index', 'python-install-mirror',
            'python-downloads', 'python-downloads-json-url', 'offline')
    if sys.version_info >= (3, 11):
        import tomllib
        try:
            config = tomllib.loads(existing)
        except ValueError as e:
            raise SystemExit(f'Invalid TOML in {path}: {e}')
        conflicts = [k for k in keys if k in config or k in config.get('pip', {})]
    else:
        conflicts = [k for k in keys if re.search(r'(?m)^\s*(?:\[\[?\s*|pip\.)?' + re.escape(k)
                                                  + r'\s*(?:=|\])', existing)]
    if conflicts:
        raise SystemExit(f'Existing settings in {path}: {", ".join(conflicts)}. '
                         'Review these settings before retrying. Your file was not changed.')
    settings = [BEGIN, 'index = [{ name = "idrl", url = ' + json.dumps(index) + ', default = true }]']
    if mirror:
        settings.extend(['python-install-mirror = ' + json.dumps(mirror), 'python-downloads = "automatic"'])
    else:
        settings.append('python-downloads = "never"')
    return ('\n'.join(settings + [END, '']) + existing).encode()


def profile_data(old):
    dest = '$HOME/.local/share/idrl/uv/' + VERSION
    text = unmarked((old or b'').decode('utf-8'))
    block = '\n'.join([BEGIN, 'case ":$PATH:" in', '  *":' + str(dest) + ':"*) ;;',
                       '  *) export PATH="' + str(dest) + ':$PATH" ;;', 'esac', END, ''])
    return (text + ('' if not text or text.endswith('\n') else '\n') + block).encode()


def path_with_tool(value, dest):
    prefix = str(dest)
    parts = [p for p in value.split(';') if p.strip().strip('"').rstrip('\\').casefold() != prefix.casefold()]
    return prefix + (';' + ';'.join(parts) if value and parts else '')


def windows_path(dest):
    import winreg
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, 'Environment', 0,
                            winreg.KEY_QUERY_VALUE | winreg.KEY_SET_VALUE) as key:
        try:
            old, kind = winreg.QueryValueEx(key, 'Path')
        except FileNotFoundError:
            old, kind = '', winreg.REG_EXPAND_SZ
        if kind not in (winreg.REG_SZ, winreg.REG_EXPAND_SZ):
            raise SystemExit('Unexpected registry type for the user PATH.')
        new = path_with_tool(old, dest)
        if new == old:
            return
        if len(new) >= 32767:
            raise SystemExit('User PATH too long.')
        winreg.SetValueEx(key, 'Path', 0, kind, new)
    try:
        import ctypes
        ctypes.windll.user32.SendMessageTimeoutW(0xFFFF, 0x001A, 0, ctypes.c_wchar_p('Environment'),
                                                2, 3000, None)
    except (OSError, AttributeError, ctypes.ArgumentError):
        print('Sign out and back in to refresh the user PATH.')


def put(path, data, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        tmp = Path(stream.name)
    try:
        tmp.write_bytes(data)
        tmp.chmod(mode)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def configure(dest, index, mirror, win):
    home = Path.home()
    root = (Path(os.environ.get('APPDATA') or home / 'AppData/Roaming') if win else
            Path(os.environ.get('XDG_CONFIG_HOME') or home / '.config'))
    config = root / 'uv/uv.toml'
    before = original(config)
    data = user_config(config, before, index, mirror)
    files = [(config, before, data)]
    if not win:
        login = next((home / f for f in ('.bash_profile', '.bash_login') if (home / f).exists()),
                     home / '.profile')
        for path in (home / '.bashrc', login):
            old = original(path)
            files.append((path, old, profile_data(old)))
    # Check parsing with the exact binary before touching user settings, also on Python < 3.11.
    with tempfile.TemporaryDirectory() as tmp:
        candidate = Path(tmp) / 'uv.toml'
        candidate.write_bytes(data)
        subprocess.run([str(dest / ('uv.exe' if win else 'uv')), '--config-file', str(candidate),
                        'python', 'list', '--only-downloads', '--offline'], check=True,
                       stdout=subprocess.DEVNULL, env={k: v for k, v in os.environ.items() if not k.startswith('UV_')})
    changed = []
    try:
        for path, old, new in files:
            if old == new:
                continue
            mode = path.stat().st_mode & 0o777 if old is not None else 0o600
            if old is not None:
                with tempfile.NamedTemporaryFile(prefix=path.name + '.idrl-', suffix='.bak',
                                                 dir=path.parent, delete=False) as backup:
                    backup.write(old)
                    print('Backup:', backup.name)
            put(path, new, mode)
            changed.append((path, old, mode))
        if win:
            windows_path(dest)
    except (Exception, SystemExit, KeyboardInterrupt):
        for path, old, mode in reversed(changed):
            if old is None:
                path.unlink(missing_ok=True)
            else:
                put(path, old, mode)
        raise
    print('Configured:', config)
    overrides = [name for name in OVERRIDES if os.getenv(name)]
    if overrides:
        print('These variables may override uv.toml. Check in a new terminal:', ', '.join(overrides))
    print('Reopen your terminal and run uv --version.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--index-url', help='Intranet PyPI simple index, saved for the current user')
    parser.add_argument('--python-mirror', help='Intranet uv Python runtime mirror')
    parser.add_argument('--wheel', type=Path, help='Use a local wheel instead of downloading it')
    parser.add_argument('--install-only', action='store_true', help='Do not change PATH or user configuration')
    parser.add_argument('--ca-cert')
    args = parser.parse_args()
    if not args.index_url and (not args.wheel or args.python_mirror):
        parser.error('Provide --index-url or use --wheel for a local installation')
    if args.index_url:
        args.index_url = endpoint(args.index_url) + '/'
    if args.python_mirror:
        args.python_mirror = endpoint(args.python_mirror)
    os_name = platform.system()
    if os_name not in WHEELS or platform.machine().lower() not in ('amd64', 'x86_64'):
        raise SystemExit('Requires Windows x64 or glibc Linux x64.')
    name, expected = WHEELS[os_name]
    dest = Path.home() / '.local/share/idrl/uv' / VERSION
    data = args.wheel.read_bytes() if args.wheel else download(args.index_url, name, args.ca_cert)
    if hashlib.sha256(data).hexdigest() != expected:
        raise SystemExit('Wheel SHA-256 mismatch. Nothing installed.')
    dest.parent.mkdir(parents=True, exist_ok=True)
    suffix = '.exe' if os_name == 'Windows' else ''
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        stage = Path(tmp) / 'verified'
        stage.mkdir()
        wheel = Path(tmp) / name
        wheel.write_bytes(data)
        with zipfile.ZipFile(wheel) as z:
            for tool in ('uv', 'uvx'):
                path = stage / (tool + suffix)
                path.write_bytes(z.read('uv-' + VERSION + '.data/scripts/' + path.name))
                path.chmod(0o755)
                subprocess.run([str(path), '--version'], check=True)
            for license_name in ('LICENSE-APACHE', 'LICENSE-MIT'):
                text = z.read('uv-' + VERSION + '.dist-info/licenses/' + license_name)
                (stage / license_name).write_bytes(text)
        if dest.exists():
            if not all((dest / f.name).is_file() and (dest / f.name).read_bytes() == f.read_bytes()
                       for f in stage.iterdir()):
                raise SystemExit('Existing installation differs. Inspect ' + str(dest))
        else:
            stage.rename(dest)
    print('Ready:', dest)
    if args.index_url and not args.install_only:
        configure(dest, args.index_url, args.python_mirror, os_name == 'Windows')


if __name__ == '__main__':
    main()
