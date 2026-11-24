#!/usr/bin/env python3
"""Antigravity DNS manager. No binary patches, credentials or route mutations."""
from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
import ipaddress
import json
import os
import pwd
from pathlib import Path
import re
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from urllib.parse import urlsplit

BEGIN = '# AG_UNLOCKER_HOSTS_BEGIN'
END = '# AG_UNLOCKER_HOSTS_END'
HELPER_PATH = Path('/Library/PrivilegedHelperTools/local.antigravity.dns.hosts')
HELPER_VERSION = '1'
CURATED_FEED_URL = 'https://raw.githubusercontent.com/Serufim/antigravity_dns_patcher/main/providers.json'
FANCY_FEED_URL = 'https://raw.githubusercontent.com/Noktomezo/RussiaFancyLists/main/src/russiafancylists/config/providers.json'
PROFILES = {
    'desktop': ('daily-cloudcode-pa.googleapis.com', 'generativelanguage.googleapis.com'),
    'ide': ('cloudcode-pa.googleapis.com', 'generativelanguage.googleapis.com'),
    'all': ('daily-cloudcode-pa.googleapis.com', 'generativelanguage.googleapis.com',
            'cloudcode-pa.googleapis.com'),
}
DOMAINS = set(PROFILES['all'])
# Bootstrap addresses only. Proxy IPs are always obtained from DNS.
DOH_PATHS = {}
PROVIDERS = (
    # Updated 2026-11-23; see providers.json and README.md.
    ('dns.zapret.moe', ('188.114.96.12', '188.114.97.12', '104.21.15.208', '172.67.164.60')),
    ('dns.dagami.ru', ('48.102.213.179',)),
    ('dns.geohide.ru', ('37.230.192.51', '45.155.204.190')),
    ('dns.malw.link', ('164.5.224.81', '179.254.166.171')),
    ('eu.geohide.ru', ('143.20.64.192', '5.175.161.3', '37.221.93.128',
                       '5.175.161.40', '37.221.93.141', '31.25.239.132', '45.13.237.213')),
    ('us.geohide.ru', ('192.255.159.241', '192.255.159.240', '192.3.233.253',
                       '107.175.76.134')),
    ('dns.bezmezhau.com', ('143.20.64.55',)),
    ('test-dns.dagami.ru', ('179.254.186.80', '45.86.72.85')),
    ('dns.dns-ai.ru', ('194.87.196.13', '45.151.102.219')),
)
REFERENCES = (
    ('dns.google', ('8.8.8.8', '8.8.4.4')),
    ('cloudflare-dns.com', ('1.1.1.1', '1.0.0.1')),
)

_STOP_EVENT = threading.Event()
_PROCS_LOCK = threading.Lock()
_ACTIVE_PROCS = set()


def reset_stop():
    _STOP_EVENT.clear()


def request_stop():
    _STOP_EVENT.set()
    with _PROCS_LOCK:
        procs = list(_ACTIVE_PROCS)
    for proc in procs:
        try:
            proc.terminate()
        except OSError:
            pass


class Failure(Exception):
    pass


class Cancelled(Failure):
    pass


def doh_endpoint(value):
    """Return hostname and exact HTTPS endpoint; preserve personalized paths."""
    url = value if '://' in value else f'https://{value}{DOH_PATHS.get(value, "/dns-query")}'
    parsed = urlsplit(url)
    if (parsed.scheme != 'https' or not parsed.hostname or parsed.username is not None
            or parsed.password is not None or parsed.query or parsed.fragment
            or parsed.port not in (None, 443) or not parsed.path.startswith('/')
            or any(c.isspace() or ord(c) < 32 for c in url)):
        raise ValueError('Нужен полный DoH URL https://имя/путь без параметров, логина и нестандартного порта')
    return parsed.hostname, url


def load_synced_providers(synced_path):
    """Load validated online-synced providers if present; ignore corrupt cache safely."""
    if not synced_path:
        return ()
    path = Path(synced_path)
    if not path.exists() or path.is_symlink() or not path.is_file():
        return ()
    try:
        payload = json.loads(path.read_text(encoding='utf-8'))
        items = payload.get('providers', []) if isinstance(payload, dict) else []
        result = []
        for item in items:
            if not isinstance(item, dict) or not isinstance(item.get('url'), str):
                continue
            url = item['url'].strip()
            doh_endpoint(url)
            bootstrap = tuple(ip for ip in item.get('bootstrap', []) if isinstance(ip, str) and public_ip(ip))
            result.append((url, bootstrap))
        return tuple(result)
    except (ValueError, OSError, TypeError):
        return ()


def load_providers(path, synced_path=None):
    """Order: user entries, online-synced providers, built-in defaults; deduplicated by DoH URL."""
    custom = []
    if path.exists():
        for number, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
            value = line.strip()
            if not value or value.startswith('#'):
                continue
            try:
                if not value.startswith('https://'):
                    raise ValueError('Вставь DoH URL с https://, а не имя DoT')
                doh_endpoint(value)
            except ValueError as exc:
                raise ValueError(f'{path.name}, строка {number}: {exc}') from exc
            custom.append((value, ()))
    synced = load_synced_providers(synced_path)
    result, seen = [], set()
    for provider in tuple(custom) + synced + PROVIDERS:
        _, url = doh_endpoint(provider[0])
        if url not in seen:
            result.append(provider)
            seen.add(url)
    return tuple(result)


def log(message):
    print(f'[{time.strftime("%H:%M:%S")}] {message}', flush=True)


def sleep_cancelable(seconds, check=None):
    until = time.monotonic() + max(0.0, seconds)
    while True:
        if _STOP_EVENT.is_set():
            raise Cancelled('Остановлено пользователем')
        if check:
            check()
        remaining = until - time.monotonic()
        if remaining <= 0:
            break
        _STOP_EVENT.wait(min(0.1, remaining))


def run(args, timeout=10, cancelable=True):
    if cancelable and _STOP_EVENT.is_set():
        raise Cancelled('Остановлено пользователем')
    try:
        with tempfile.TemporaryFile() as out_f, tempfile.TemporaryFile() as err_f:
            proc = subprocess.Popen(args, stdout=out_f, stderr=err_f)
            if cancelable:
                with _PROCS_LOCK:
                    _ACTIVE_PROCS.add(proc)
            deadline = time.monotonic() + timeout
            try:
                while True:
                    rc = proc.poll()
                    if cancelable and _STOP_EVENT.is_set():
                        if rc is None:
                            proc.terminate()
                            try:
                                proc.wait(timeout=0.3)
                            except subprocess.TimeoutExpired:
                                proc.kill()
                                proc.wait()
                        raise Cancelled('Остановлено пользователем')
                    if rc is not None:
                        break
                    if time.monotonic() >= deadline:
                        proc.terminate()
                        try:
                            proc.wait(timeout=0.3)
                        except subprocess.TimeoutExpired:
                            proc.kill()
                            proc.wait()
                        raise subprocess.TimeoutExpired(args, timeout)
                    time.sleep(0.05)
            finally:
                if cancelable:
                    with _PROCS_LOCK:
                        _ACTIVE_PROCS.discard(proc)
            out_f.seek(0)
            stdout = out_f.read().decode(errors='replace')
            if rc:
                raise Failure(f'{args[0]}: exit {rc}')
            return stdout
    except Cancelled:
        raise
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Failure(f'{args[0]}: {type(exc).__name__}') from exc


def public_ip(value):
    try:
        ip = ipaddress.ip_address(value)
        return ip.version == 4 and ip.is_global and not ip.is_multicast
    except ValueError:
        return False


def dns_query(domain, ident):
    labels = domain.encode('ascii').split(b'.')
    return (struct.pack('!6H', ident, 0x100, 1, 0, 0, 0)
            + b''.join(bytes([len(x)]) + x for x in labels) + b'\0\0\1\0\1')


def dns_answers(data, domain, ident):
    """Bounded DNS parser. Follow CNAMEs, never accept unrelated A records."""
    if not 12 <= len(data) <= 65535:
        raise Failure('DNS: неверная длина')
    rid, flags, qd, an, ns, ar = struct.unpack_from('!6H', data)
    if rid != ident or not flags & 0x8000 or flags & 0x7a0f or qd != 1:
        raise Failure('DNS: неверный ID/flags/rcode/question count')

    def name(start):
        off, end, labels, seen = start, None, [], set()
        for _ in range(128):
            if off >= len(data) or off in seen:
                raise Failure('DNS: цикл/обрезанное имя')
            seen.add(off)
            n = data[off]
            off += 1
            if n == 0:
                try:
                    return b'.'.join(labels).decode('ascii').lower(), end or off
                except UnicodeDecodeError as exc:
                    raise Failure('DNS: неверное имя') from exc
            if n & 0xc0 == 0xc0:
                if off >= len(data):
                    raise Failure('DNS: обрезанный указатель')
                end = end or off + 1
                off = ((n & 63) << 8) | data[off]
            else:
                if n > 63 or off + n > len(data):
                    raise Failure('DNS: неверная метка')
                labels.append(data[off:off+n])
                off += n
                if len(b'.'.join(labels)) > 253:
                    raise Failure('DNS: длинное имя')
        raise Failure('DNS: слишком много указателей')

    question, off = name(12)
    if question != domain or data[off:off+4] != b'\0\1\0\1':
        raise Failure('DNS: чужой вопрос')
    off += 4
    aliases, records = {}, []
    for index in range(an + ns + ar):
        owner, off = name(off)
        if off + 10 > len(data):
            raise Failure('DNS: обрезанный RR')
        kind, cls, ttl, size = struct.unpack_from('!HHIH', data, off)
        off += 10
        if off + size > len(data):
            raise Failure('DNS: обрезанные данные RR')
        if index < an and cls == 1:
            if kind == 5:
                target, stop = name(off)
                if stop != off + size or owner in aliases:
                    raise Failure('DNS: неверный CNAME')
                aliases[owner] = target
            elif kind == 1:
                if size != 4:
                    raise Failure('DNS: неверная A-запись')
                records.append((owner, socket.inet_ntoa(data[off:off+4]), ttl))
        off += size
    if off != len(data):
        raise Failure('DNS: лишние данные')
    allowed, current = set(), domain
    for _ in range(128):
        if current in allowed:
            raise Failure('DNS: цикл CNAME')
        allowed.add(current)
        if current not in aliases:
            break
        current = aliases[current]
    else:
        raise Failure('DNS: длинная цепочка CNAME')
    return sorted({ip for owner, ip, ttl in records if owner in allowed and public_ip(ip)})


@dataclass
class Reply:
    code: int
    peer: str
    elapsed: float
    content_type: str
    body: bytes


def curl(url, interface=None, resolve=None, post=False):
    # curl uses the system trust store; never -k, never tokens, never environment proxies.
    if _STOP_EVENT.is_set():
        raise Cancelled('Остановлено пользователем')
    with tempfile.TemporaryDirectory(prefix='ag-dns-') as tmp:
        body = Path(tmp) / 'body'
        args = ['/usr/bin/curl', '--noproxy', '*', '--silent', '--show-error',
                '--connect-timeout', '3', '--max-time', '7', '--max-filesize', '1048576',
                '--output', str(body), '--write-out',
                '%{http_code}\t%{remote_ip}\t%{time_total}\t%{content_type}', url]
        if interface:
            args += ['--interface', interface]
        if resolve:
            host, ip = resolve
            args += ['--resolve', f'{host}:443:{ip}']
        if '?dns=' in url:
            args += ['--http2', '-H', 'accept: application/dns-message']
        if post:
            args += ['-H', 'Content-Type: application/json', '--data', '{}']
        result = run(args, timeout=9).split('\t', 3)
        if len(result) != 4:
            raise Failure('curl: неполный результат')
        try:
            return Reply(int(result[0]), result[1], float(result[2]), result[3], body.read_bytes())
        except (ValueError, OSError) as exc:
            raise Failure('curl: неверный результат') from exc


def route(ip='default'):
    text = run(['/sbin/route', '-n', 'get', ip])
    fields = dict(re.findall(r'^\s*(interface|gateway):\s*(\S+)', text, re.M))
    if 'interface' not in fields:
        raise Failure('Маршрут не найден')
    return fields['interface'], fields.get('gateway', '')


def tunnel(interface):
    return interface.startswith(('utun', 'ipsec', 'ppp', 'tun', 'tap'))


@dataclass(frozen=True)
class Network:
    mode: str
    physical: str
    source: str
    default: tuple

    @classmethod
    def capture(cls, mode, interface=None):
        default = route()
        physical = interface
        if not physical:
            output = run(['/usr/sbin/netstat', '-rn', '-f', 'inet'])
            physical = next((x.split()[-1] for x in output.splitlines()
                             if x.split()[:1] == ['default'] and not tunnel(x.split()[-1])), None)
        if not physical or tunnel(physical):
            raise Failure('Не найден физический интерфейс; укажи --interface en0')
        source = run(['/usr/sbin/ipconfig', 'getifaddr', physical]).strip()
        if mode == 'auto':
            mode = 'vpn' if tunnel(default[0]) else 'direct'
        if mode == 'vpn' and not tunnel(default[0]):
            raise Failure('Режим vpn требует активного туннеля')
        return cls(mode, physical, source, default)

    @property
    def probe_interface(self):
        return self.physical if self.mode == 'direct' else None

    def unchanged(self):
        try:
            return self == Network.capture(self.mode, self.physical)
        except Failure:
            return False

    def route_matches(self, ip):
        try:
            interface, _ = route(ip)
            return interface == (self.physical if self.mode == 'direct' else self.default[0])
        except Failure:
            return False


_HOST_CACHE = None
_HOST_CACHE_LOCK = threading.Lock()


@contextmanager
def _host_resolve_cache():
    global _HOST_CACHE
    cache = {}
    with _HOST_CACHE_LOCK:
        prev = _HOST_CACHE
        _HOST_CACHE = cache
    try:
        yield cache
    finally:
        with _HOST_CACHE_LOCK:
            _HOST_CACHE = prev


def _fresh_addresses(host, network):
    cache = _HOST_CACHE
    if cache is not None:
        with _HOST_CACHE_LOCK:
            if host in cache:
                return cache[host]
    fresh = set()
    for reference in REFERENCES:
        fresh.update(resolve_wire(host, reference, network))
    if cache is not None:
        with _HOST_CACHE_LOCK:
            cache[host] = fresh
    return fresh


def resolve(domain, provider, network):
    # Refresh resolver addresses via independent DoH, bypassing system hosts pins.
    # Static bootstrap remains available when both reference services fail.
    source, addresses = provider
    host, _ = doh_endpoint(source)
    if host not in {p[0] for p in REFERENCES}:
        fresh = _fresh_addresses(host, network)
        if fresh:
            in_both = [ip for ip in addresses if ip in fresh]
            addresses = tuple(in_both) + tuple(sorted(fresh - set(in_both)))
    return resolve_wire(domain, (source, addresses), network)


def resolve_wire(domain, provider, network):
    source, addresses = provider
    host, endpoint = doh_endpoint(source)
    ident = int.from_bytes(os.urandom(2), 'big')
    query = base64.urlsafe_b64encode(dns_query(domain, ident)).decode().rstrip('=')
    for ip in addresses:
        if _STOP_EVENT.is_set():
            raise Cancelled('Остановлено пользователем')
        try:
            reply = curl(f'{endpoint}?dns={query}', network.physical, (host, ip))
            if reply.code != 200 or reply.content_type.split(';')[0].lower() != 'application/dns-message':
                continue
            result = dns_answers(reply.body, domain, ident)
            if result:
                return result
        except Cancelled:
            raise
        except Failure:
            continue
    return []


def probe(domain, ip, network, stable=False):
    """401 is transport evidence only. Never claim that generation is authorized."""
    try:
        samples = []
        for attempt in range(3 if stable else 1):
            if _STOP_EVENT.is_set():
                raise Cancelled('Остановлено пользователем')
            cloud = 'cloudcode-pa.' in domain
            path = '/v1internal:loadCodeAssist' if cloud else '/'
            r = curl('https://' + domain + path, network.probe_interface, (domain, ip), cloud)
            if r.peer != ip:
                raise Failure('peer IP отличается от кандидата')
            if cloud:
                try:
                    error = json.loads(r.body).get('error', {})
                except (ValueError, AttributeError):
                    raise Failure('API вернул не JSON')
                if r.code != 401 or not isinstance(error, dict) or error.get('status') != 'UNAUTHENTICATED':
                    raise Failure(f'API HTTP {r.code}: не ожидаемый анонимный ответ')
            elif r.code not in (200, 204, 404):
                raise Failure(f'HTTP {r.code}')
            samples.append(r.elapsed)
            if stable and attempt != 2:
                sleep_cancelable(.5)
        return True, max(samples), 'TLS/API transport OK; генерация не проверена'
    except Cancelled:
        raise
    except Failure as exc:
        return False, float('inf'), str(exc)


def split_hosts(data, strict=True):
    """Preserve all bytes outside our one well-formed block."""
    outside, pins, inside, seen = [], {}, False, False
    for line in data.splitlines(keepends=True):
        marker = line.rstrip(b'\r\n')
        if marker == BEGIN.encode():
            if inside or seen:
                raise Failure('Повторный hosts-блок; требуется ручная проверка')
            inside, seen = True, True
        elif marker == END.encode():
            if not inside:
                raise Failure('Неожиданный конец hosts-блока')
            inside = False
        elif inside:
            if not strict:
                continue
            parts = line.decode('ascii', errors='replace').split()
            if len(parts) != 2 or parts[1] not in DOMAINS or not public_ip(parts[0]) or parts[1] in pins:
                raise Failure('Некорректная запись управляемого hosts-блока')
            pins[parts[1]] = parts[0]
        else:
            outside.append(line)
    if inside:
        raise Failure('Незакрытый hosts-блок')
    return b''.join(outside), pins


def render_hosts(data, pins):
    outside, _ = split_hosts(data, strict=bool(pins))
    if not pins:
        return outside
    if any(domain not in DOMAINS or not public_ip(ip) for domain, ip in pins.items()):
        raise Failure('Неверный DNS-план')
    separator = b'' if not outside or outside.endswith(b'\n') else b'\n'
    block = BEGIN + '\n' + ''.join(f'{ip} {domain}\n' for domain, ip in sorted(pins.items())) + END + '\n'
    return outside + separator + block.encode('ascii')


def atomic_write(path, data, metadata=None):
    fd, name = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(data)
            if metadata:
                os.fchown(stream.fileno(), metadata.st_uid, metadata.st_gid)
                os.fchmod(stream.fileno(), stat.S_IMODE(metadata.st_mode))
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


@contextmanager
def locked(path, timeout=0.0):
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        deadline = time.monotonic() + max(0.0, timeout)
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError as exc:
                if time.monotonic() >= deadline:
                    raise Failure('Другой процесс уже выполняет эту операцию') from exc
                time.sleep(0.05)
        yield
    finally:
        os.close(fd)


def helper_status(helper_path=HELPER_PATH):
    path = Path(helper_path)
    installed = path.exists() and not path.is_symlink() and path.is_file()
    ready = False
    version = ''
    if installed:
        try:
            proc = subprocess.run(
                ['/usr/bin/sudo', '-n', str(path), '--version'],
                capture_output=True, text=True, timeout=2,
            )
            if proc.returncode == 0:
                version = proc.stdout.strip()
                ready = (version == HELPER_VERSION)
        except (OSError, subprocess.TimeoutExpired):
            pass
    return {
        'installed': installed,
        'ready': ready,
        'version': version,
        'expected_version': HELPER_VERSION,
        'path': str(path),
    }


def helper_available(helper_path=HELPER_PATH):
    return helper_status(helper_path)['ready']


class Hosts:
    def __init__(self, path, use_helper=None, helper_path=HELPER_PATH):
        self.path = Path(path).absolute()
        self.helper_path = Path(helper_path)
        if use_helper is None:
            use_helper = (self.path == Path('/etc/hosts') and os.geteuid() != 0 and helper_available(self.helper_path))
        self.use_helper = bool(use_helper)
        self.lock = Path(str(self.path) + '.ag-v3.lock')
        if self.use_helper:
            support_dir = Path.home() / 'Library/Application Support/AG unlock'
            support_dir.mkdir(parents=True, exist_ok=True)
            self.watch_lock = support_dir / 'ag-v3.watch'
        else:
            self.watch_lock = Path(str(self.path) + '.ag-v3.watch')
        self.control = Path(str(self.path) + '.ag-v3.session')
        self.backup = Path(str(self.path) + '.ag-v3.backup')

    def _helper_run(self, args):
        try:
            proc = subprocess.run(
                ['/usr/bin/sudo', '-n', str(self.helper_path)] + list(args),
                capture_output=True, text=True, timeout=10,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise Failure(f'helper: {type(exc).__name__}') from exc
        if proc.returncode == 2:
            raise Cancelled(proc.stderr.strip() or 'Сеанс остановлен командой recover')
        if proc.returncode != 0:
            raise Failure(proc.stderr.strip() or f'helper: exit {proc.returncode}')
        return proc.stdout.strip()

    def read(self):
        if self.path.is_symlink() or not self.path.is_file():
            raise Failure('Hosts должен быть обычным файлом')
        return self.path.read_bytes()

    def pins(self):
        return split_hosts(self.read())[1]

    def token(self):
        try:
            return self.control.read_text().strip()
        except (FileNotFoundError, PermissionError):
            return ''

    def begin(self):
        if self.use_helper:
            return self._helper_run(['begin'])
        with locked(self.lock, timeout=3.0):
            token = str(uuid.uuid4())
            atomic_write(self.control, token.encode())
            # Never inherit stale pins from a previous session / a different network.
            self._write({})
            return token

    def write(self, pins, token):
        if self.use_helper:
            if pins:
                pairs = [f'{domain}={ip}' for domain, ip in sorted(pins.items())]
                self._helper_run(['apply', token] + pairs)
            else:
                self._helper_run(['clear', token])
            return
        with locked(self.lock, timeout=3.0):
            if self.token() != token:
                raise Cancelled('Сеанс остановлен командой recover')
            self._write(pins)

    def recover(self):
        if self.use_helper:
            self._helper_run(['recover'])
            return
        with locked(self.lock, timeout=3.0):
            atomic_write(self.control, b'')  # Cancels an active watch before it can reapply.
            self._write({})

    def finish(self, token):
        if self.use_helper:
            self._helper_run(['finish', token])
            return
        with locked(self.lock, timeout=3.0):
            if self.token() == token:
                self._write({})
                atomic_write(self.control, b'')

    def _write(self, pins):
        original = self.read()
        info = self.path.stat()
        changed = render_hosts(original, pins)
        if changed == original:
            return
        # Backup outside block preserved; never follow a backup symlink.
        if self.backup.is_symlink():
            raise Failure('Backup является symlink')
        if self.path.read_bytes() != original:
            raise Failure('Hosts изменился другим процессом')
        atomic_write(self.backup, original, info)
        atomic_write(self.path, changed, info)
        if self.path == Path('/etc/hosts'):
            for args in (['/usr/bin/dscacheutil', '-flushcache'],
                         ['/usr/bin/killall', '-HUP', 'mDNSResponder']):
                try:
                    run(args, cancelable=False)
                except Failure:
                    log('Не удалось сбросить DNS-кэш; требуется перезапуск приложения.')


def parallel(function, values):
    with ThreadPoolExecutor(max_workers=8) as pool:
        return list(pool.map(function, values))


def _load_google_ranges(network):
    reply = curl('https://www.gstatic.com/ipranges/goog.json', network.physical)
    try:
        if reply.code != 200:
            raise ValueError('HTTP')
        ranges = [ipaddress.ip_network(x['ipv4Prefix']) for x in json.loads(reply.body)['prefixes']
                  if 'ipv4Prefix' in x]
        if not ranges:
            raise ValueError('empty')
        return ranges
    except (ValueError, KeyError, TypeError) as exc:
        raise Failure('Нет проверенного списка Google IP ranges') from exc


def _resolve_references(domains, network):
    jobs = [(d, p) for d in domains for p in REFERENCES]
    answers = parallel(lambda job: (job[0], resolve_wire(*job, network)), jobs)
    refs = {}
    for domain in domains:
        ips = {ip for d, found in answers if d == domain for ip in found}
        if not ips:
            raise Failure(f'{domain}: нет доверенного DNS-эталона')
        refs[domain] = ips
    return refs


def parse_curated_feed(raw_bytes):
    payload = json.loads(raw_bytes)
    items = payload.get('providers', []) if isinstance(payload, dict) else []
    parsed = []
    seen = set()
    for item in items:
        if not isinstance(item, dict) or not isinstance(item.get('url'), str):
            continue
        raw_url = item['url'].strip()
        try:
            _, url = doh_endpoint(raw_url)
        except ValueError:
            continue
        if url in seen:
            continue
        seen.add(url)
        bootstrap = tuple(ip for ip in item.get('bootstrap', []) if isinstance(ip, str) and public_ip(ip))
        parsed.append({
            'url': url,
            'name': str(item.get('name') or url),
            'bootstrap': list(bootstrap),
            'source': str(item.get('source') or 'curated'),
        })
    if not parsed:
        raise Failure('Пустой или неверный список провайдеров')
    return parsed


def parse_fancy_feed(raw_bytes):
    payload = json.loads(raw_bytes)
    if not isinstance(payload, list):
        raise Failure('Неверный формат providers.json RussiaFancyLists')
    parsed = []
    seen = set()
    for item in payload:
        if not isinstance(item, dict):
            continue
        endpoints = item.get('doh_endpoints')
        if not isinstance(endpoints, dict):
            continue
        name = str(item.get('name') or item.get('key') or '')
        for ep_url in endpoints.values():
            if not isinstance(ep_url, str):
                continue
            raw_url = ep_url.strip()
            try:
                _, url = doh_endpoint(raw_url)
            except ValueError:
                continue
            if url in seen:
                continue
            seen.add(url)
            parsed.append({
                'url': url,
                'name': name or url,
                'bootstrap': [],
                'source': 'RussiaFancyLists',
            })
    return parsed


def probe_provider(provider, network, domains=PROFILES['desktop'], references=None, ranges=None, stable=False):
    """Read-only provider diagnostic without touching hosts."""
    if ranges is None:
        ranges = _load_google_ranges(network)
    if references is None:
        references = _resolve_references(domains, network)
    with _host_resolve_cache():
        answers = parallel(lambda d: (d, resolve(d, provider, network)), domains)
    selected = {}
    latencies = []
    failure_reasons = []
    has_any_dns = False
    has_google_only = False
    for domain, ips in answers:
        if _STOP_EVENT.is_set():
            raise Cancelled('Остановлено пользователем')
        if not ips:
            failure_reasons.append(f'{domain}: DNS не ответил')
            continue
        has_any_dns = True
        ref_ips = references[domain]
        candidates = sorted(ip for ip in ips if ip not in ref_ips
                            and not any(ipaddress.ip_address(ip) in block for block in ranges))
        if not candidates:
            has_google_only = True
            failure_reasons.append(f'{domain}: вернул обычный IP Google')
            continue
        checked = parallel(lambda ip: (ip, probe(domain, ip, network, stable=stable)), candidates)
        good = [(elapsed, ip) for ip, (ok, elapsed, reason) in checked if ok]
        if good:
            best_elapsed, best_ip = min(good)
            selected[domain] = best_ip
            latencies.append(best_elapsed)
        else:
            for ip, (_, _, reason) in checked:
                failure_reasons.append(f'{domain} {ip}: {reason}')
    if len(selected) == len(domains):
        ms = max(1, round(max(latencies) * 1000))
        return {
            'ok': True,
            'status': 'ok',
            'latency_ms': ms,
            'plan': selected,
            'message': f'✓ DNS / TLS / API доступны ({ms} мс)',
        }
    joined = '; '.join(failure_reasons)
    if has_google_only and not any('exit ' in r or 'HTTP' in r or 'JSON' in r for r in failure_reasons):
        return {
            'ok': False,
            'status': 'google_only',
            'latency_ms': None,
            'plan': selected,
            'message': '⚠ Не поддерживает Antigravity (обычный IP Google)',
        }
    if not has_any_dns:
        return {
            'ok': False,
            'status': 'no_dns',
            'latency_ms': None,
            'plan': selected,
            'message': '✕ DNS не ответил (тайм-аут или блокировка)',
        }
    if 'exit 60' in joined:
        msg = '✕ Ошибка TLS-сертификата прокси'
        st = 'tls_error'
    elif 'exit 28' in joined:
        msg = '✕ Прокси недоступен (тайм-аут)'
        st = 'proxy_timeout'
    else:
        msg = '✕ ' + (failure_reasons[0] if failure_reasons else 'План не прошёл проверку')
        st = 'api_error'
    return {'ok': False, 'status': st, 'latency_ms': None, 'plan': selected, 'message': msg}


def sync_providers(synced_path, network=None, curated_url=CURATED_FEED_URL,
                   fancy_url=FANCY_FEED_URL, include_fancy=True):
    """Fetch curated and optional RussiaFancyLists DoH feeds; keep only daily-cloudcode-pa proxies."""
    if network is None:
        network = Network.capture('auto', None)
    warnings = []
    entries = []
    curated_ok = False
    try:
        reply = curl(curated_url, network.physical)
        if reply.code != 200:
            raise Failure(f'HTTP {reply.code}')
        entries = parse_curated_feed(reply.body)
        curated_ok = True
    except (Failure, ValueError, TypeError) as exc:
        warnings.append(f'Основной список из сети недоступен ({exc}); использован встроенный резерв.')
        entries = [
            {
                'url': doh_endpoint(p[0])[1],
                'name': p[0],
                'bootstrap': list(p[1]),
                'source': 'builtin',
            }
            for p in PROVIDERS
        ]
    seen_urls = {entry['url'] for entry in entries}
    curated_count = len(entries)

    fancy_ok = False
    fancy_checked = 0
    fancy_added = 0
    fancy_skipped_google = 0
    fancy_unreachable = 0
    if include_fancy:
        try:
            reply = curl(fancy_url, network.physical)
            if reply.code != 200:
                raise Failure(f'HTTP {reply.code}')
            fancy_candidates = [c for c in parse_fancy_feed(reply.body) if c['url'] not in seen_urls]
            fancy_ok = True
            if fancy_candidates:
                ranges = _load_google_ranges(network)
                target_domain = PROFILES['desktop'][0]
                ref_ips = _resolve_references((target_domain,), network)[target_domain]
                with _host_resolve_cache():
                    def check_candidate(item):
                        ips = resolve(target_domain, (item['url'], tuple(item['bootstrap'])), network)
                        host, _ = doh_endpoint(item['url'])
                        fresh = sorted(_fresh_addresses(host, network))
                        proxy_ips = [ip for ip in ips if ip not in ref_ips
                                     and not any(ipaddress.ip_address(ip) in block for block in ranges)]
                        return item, ips, proxy_ips, fresh
                    checked = parallel(check_candidate, fancy_candidates)
                for item, ips, proxy_ips, fresh in checked:
                    fancy_checked += 1
                    if not ips:
                        fancy_unreachable += 1
                    elif not proxy_ips:
                        fancy_skipped_google += 1
                    else:
                        item['bootstrap'] = fresh
                        entries.append(item)
                        seen_urls.add(item['url'])
                        fancy_added += 1
        except (Failure, ValueError, TypeError) as exc:
            warnings.append(f'RussiaFancyLists недоступен ({exc}).')

    if not curated_ok and (not include_fancy or not fancy_ok):
        raise Failure('Не удалось загрузить списки DNS из сети')

    synced_file = Path(synced_path)
    synced_file.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        'version': 1,
        'updated_at': time.strftime('%Y-%m-%dT%H:%M:%S'),
        'providers': entries,
    }
    atomic_write(synced_file, json.dumps(payload, ensure_ascii=False, indent=2).encode('utf-8'))
    return {
        'curated_count': curated_count,
        'fancy_checked': fancy_checked,
        'fancy_added': fancy_added,
        'fancy_skipped_google': fancy_skipped_google,
        'fancy_unreachable': fancy_unreachable,
        'warnings': warnings,
        'total': len(entries),
    }


class Planner:
    def __init__(self, domains, network, providers=None):
        self.domains = domains
        self.network = network
        self.providers = PROVIDERS if providers is None else tuple(providers)
        self.rejected = set()
        if not self.providers:
            raise Failure('Не выбраны DNS-провайдеры')

    def discover(self, current=None):
        current = current or {}
        net = self.network
        if _STOP_EVENT.is_set():
            raise Cancelled('Остановлено пользователем')
        ranges = _load_google_ranges(net)
        jobs = [(d, p) for d in self.domains for p in self.providers + REFERENCES]
        with _host_resolve_cache():
            answers = parallel(lambda job: (job[0], job[1][0], resolve(*job, net)), jobs)
        if _STOP_EVENT.is_set():
            raise Cancelled('Остановлено пользователем')
        plan = {}
        for domain in self.domains:
            reference = {ip for d, provider, ips in answers if d == domain
                         and provider in {p[0] for p in REFERENCES} for ip in ips}
            if not reference:
                raise Failure(f'{domain}: нет доверенного DNS-эталона')
            candidates = set()
            for d, provider, ips in answers:
                if d == domain and provider in {p[0] for p in self.providers}:
                    log(f'{domain} @ {provider}: {", ".join(ips) or "нет ответа"}')
                    candidates.update(ips)
            candidates = sorted(ip for ip in candidates if ip not in reference and ip not in self.rejected
                                and not any(ipaddress.ip_address(ip) in block for block in ranges))
            checked = parallel(lambda ip: (ip, probe(domain, ip, net, stable=True)), candidates)
            good = []
            for ip, (ok, elapsed, reason) in checked:
                log(f'{domain} {ip}: {reason}')
                if ok:
                    good.append((ip != current.get(domain), elapsed, ip))
            if not good:
                raise Failure(f'{domain}: доступных прокси нет; полный план не сформирован')
            plan[domain] = min(good)[2]
        if not net.unchanged():
            raise Failure('Сеть изменилась во время проверки')
        return plan

    def healthy(self, pins):
        if set(pins) != set(self.domains) or not self.network.unchanged():
            return False
        # Route guard is also required after a VPN switches off/on.
        if not all(self.network.route_matches(ip) for ip in pins.values()):
            return False
        results = parallel(lambda pair: probe(*pair, self.network), list(pins.items()))
        return all(result[0] for result in results)


class RegionLog:
    """Read only new log bytes; never read credentials or copy log contents to output."""
    def __init__(self, path):
        self.path = Path(path)
        self.identity = None
        self.offset = 0
        self.pending = b''
        self.reset()

    def reset(self):
        try:
            info = self.path.stat()
            self.identity = (info.st_dev, info.st_ino)
            self.offset = info.st_size
        except FileNotFoundError:
            self.identity, self.offset = None, 0
        self.pending = b''

    def failed(self):
        try:
            with self.path.open('rb') as stream:
                info = os.fstat(stream.fileno())
                identity = (info.st_dev, info.st_ino)
                if identity != self.identity or info.st_size < self.offset:
                    self.offset, self.pending = 0, b''
                self.identity = identity
                # Bound memory and skip stale backlog after a long suspension.
                if info.st_size - self.offset > 1048576:
                    self.offset, self.pending = info.st_size - 1048576, b''
                stream.seek(self.offset)
                data = self.pending + stream.read(1048576)
                self.offset = stream.tell()
        except FileNotFoundError:
            return False
        lines = data.split(b'\n')
        self.pending = lines.pop()[-16384:]
        return any(b'User location is not supported for the API use' in line
                   and b'FAILED_PRECONDITION' in line for line in lines)


class Controller:
    """Withdraw on failure. There is no 'keep last broken pins' state."""
    def __init__(self, hosts, token, planner, region_log=None):
        self.hosts, self.token, self.planner = hosts, token, planner
        self.last_discovery = 0.0
        self.region_log = region_log
        self.applied_at = None

    def tick(self, now):
        if self.hosts.token() != self.token:
            raise Cancelled('Сеанс отменён')
        pins = self.hosts.pins()
        if not self.planner.network.unchanged():
            self.hosts.write({}, self.token)
            raise Failure('Сеть изменилась; пины сняты. Ожидаю подходящий маршрут.')
        if (pins and self.region_log and self.applied_at is not None
                and now - self.applied_at >= 30 and self.region_log.failed()):
            # The app does not log the actual peer: reject this attempted set as a
            # heuristic, not as proof that these proxies caused the refusal.
            self.planner.rejected.update(pins.values())
            self.hosts.write({}, self.token)
            log('Новый региональный отказ в логе. Исключаю текущие адреса до конца сеанса; ищу другой выход.')
            pins = {}
        if pins and not self.planner.healthy(pins):
            # Do not wait minutes while the application's UI is blocked by this IP.
            self.hosts.write({}, self.token)
            log('Недоступные пины сняты; приложение снова использует обычный DNS.')
            pins = {}
        if pins and now - self.last_discovery < 600:
            log('Текущие пины доступны. Право генерации не проверено.')
            return
        try:
            plan = self.planner.discover(pins)
        except Cancelled:
            raise
        except Failure:
            if pins and self.planner.healthy(pins):
                log('Провайдеры недоступны; существующие пины заново проверены и пока сохранены.')
                # Retry provider discovery next cycle without declaring a refresh success.
                return
            raise
        # Second verification closes the discovery-to-write interval.
        if not self.planner.healthy(plan):
            raise Failure('План не прошёл итоговую проверку маршрута и API')
        self.hosts.write(plan, self.token)
        if plan != pins:
            self.applied_at = time.monotonic()
            if self.region_log:
                self.region_log.reset()
        self.last_discovery = now
        log('Применён план: ' + ', '.join(f'{d} → {ip}' for d, ip in plan.items()))
        log('Проверь запрос в Antigravity; при старых соединениях перезапусти приложение.')


def watch(hosts, domains, mode, interface, interval, cycles=0, providers=None, region_log=None, stop_file=None):
    reset_stop()
    stop_path = Path(stop_file) if stop_file else None
    allowed_uids = {os.getuid()}
    if 'SUDO_UID' in os.environ:
        try:
            allowed_uids.add(int(os.environ['SUDO_UID']))
        except ValueError:
            pass

    def _stop_requested():
        if stop_path is not None:
            try:
                if stop_path.is_symlink():
                    return False
                info = stop_path.stat()
                if info.st_uid in allowed_uids and info.st_size > 0:
                    return True
            except FileNotFoundError:
                pass
        return False

    with locked(hosts.watch_lock):
        token = hosts.begin()
        monitor_done = threading.Event()

        def _watch_cancel():
            while not monitor_done.wait(0.15):
                try:
                    if hosts.token() != token or _stop_requested():
                        request_stop()
                        return
                except OSError:
                    pass

        watcher = threading.Thread(target=_watch_cancel, daemon=True)
        watcher.start()
        controller, failures, count = None, 0, 0
        try:
            while not cycles or count < cycles:
                count += 1
                if _stop_requested() or _STOP_EVENT.is_set() or hosts.token() != token:
                    raise Cancelled('Остановлено восстановлением')
                try:
                    network = Network.capture(mode, interface)
                    if controller is None or controller.planner.network != network:
                        hosts.write({}, token)
                        rejected = controller.planner.rejected if controller else set()
                        planner = Planner(domains, network, providers)
                        planner.rejected.update(rejected)
                        controller = Controller(hosts, token, planner, region_log)
                        log(f'Сеанс: {network.mode}; физический интерфейс {network.physical}.')
                    controller.tick(time.monotonic())
                    failures = 0
                except Cancelled:
                    raise
                except (Failure, OSError) as exc:
                    # A plan failure must not leave a startup-blocking old block behind.
                    hosts.write({}, token)
                    failures += 1
                    log(f'Пины сняты/не установлены: {exc}')
                if cycles and count >= cycles:
                    break
                delay = min(interval * (2 ** min(failures, 4)), max(interval, 120))
                def _check_cancel():
                    if _stop_requested() or hosts.token() != token:
                        request_stop()
                        raise Cancelled('Остановлено восстановлением')
                sleep_cancelable(delay, check=_check_cancel)
        finally:
            monitor_done.set()
            hosts.finish(token)
            reset_stop()
            log('Сеанс завершён; его DNS-пины сняты.')


def status(hosts):
    pins = hosts.pins()
    print('Управляемые пины:', json.dumps(pins, ensure_ascii=False) if pins else 'нет')
    print('Маршрут:', route())
    if hosts.use_helper:
        print('Запись hosts: без пароля (через помощник)')
    else:
        print('Запись hosts:', 'доступна' if os.access(hosts.path, os.W_OK) else 'нужен sudo')
    print('Проверка доступности API не подтверждает доступ к генерации.')


def main(argv=None):
    reset_stop()
    aliases = {'--dns-plan': 'plan', '--dns-auto': 'watch', '--dns-revert': 'recover',
               '--recover': 'recover', '--diagnose': 'status', '--dns-check': 'check'}
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv:
        argv[0] = aliases.get(argv[0], argv[0])
    parser = argparse.ArgumentParser(description='AG DNS v3: диагностика и временные пины; без патча приложения')
    parser.add_argument('command', choices=('status', 'check', 'plan', 'watch', 'recover', 'sync'))
    parser.add_argument('--profile', choices=PROFILES, default=os.environ.get('AG_PROFILE', 'desktop'))
    parser.add_argument('--path', choices=('auto', 'vpn', 'direct'), default=os.environ.get('AG_PATH', 'auto'))
    parser.add_argument('--interface', default=os.environ.get('AG_INTERFACE') or None)
    parser.add_argument('--hosts', type=Path, default=Path(os.environ.get('AG_HOSTS', '/etc/hosts')))
    parser.add_argument('--interval', type=int, default=15)
    parser.add_argument('--cycles', type=int, default=0, help='0 = работать до Ctrl-C')
    parser.add_argument('--providers-file', type=Path,
                        default=Path(__file__).resolve().with_name('antigravity_dns.txt'),
                        help='Файл дополнительных DoH URL, по одному на строку')
    parser.add_argument('--synced-file', type=Path,
                        help='Кэш синхронизированных публичных DNS')
    parser.add_argument('--stop-file', type=Path,
                        help='Файл сигнала мгновенной остановки для watch')
    parser.add_argument('--no-fancy', action='store_true',
                        help='При sync не проверять кандидатов из RussiaFancyLists')
    parser.add_argument('--provider', action='append',
                        help='Использовать только выбранный DNS; можно повторять. По умолчанию все.')
    parser.add_argument('--log-file', type=Path, help='Лог Antigravity для смены выхода при региональном отказе')
    parser.add_argument('--no-region-switch', action='store_true', help='Отключить смену выхода по логу')
    args = parser.parse_args(argv)
    if args.profile not in PROFILES or args.path not in ('auto', 'vpn', 'direct'):
        parser.error('Неверные AG_PROFILE/AG_PATH')
    if not 5 <= args.interval <= 300 or not 0 <= args.cycles <= 10000:
        parser.error('interval: 5..300; cycles: 0..10000')
    hosts = Hosts(args.hosts)
    synced_file = args.synced_file or args.providers_file.with_name('synced_dns.json')
    providers = ()
    if args.command not in ('recover', 'status', 'sync'):
        try:
            available = load_providers(args.providers_file, synced_file)
        except (ValueError, OSError) as exc:
            parser.error(str(exc))
        providers = tuple(p for p in available if not args.provider or p[0] in args.provider
                          or doh_endpoint(p[0])[0] in args.provider)
        if args.provider:
            for selected in args.provider:
                if not any(selected in (p[0], doh_endpoint(p[0])[0]) for p in available):
                    parser.error(f'Неизвестный DNS-провайдер: {selected}')

    def stop(signum, frame):
        request_stop()
        raise KeyboardInterrupt

    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, stop)
    try:
        if args.command == 'recover':
            hosts.recover()
            log('Пины сняты; активный v3 watch отменён. Можно открыть Antigravity.')
            return 0
        if args.command == 'status':
            status(hosts)
            return 0
        if args.command == 'sync':
            report = sync_providers(synced_file, include_fancy=not args.no_fancy)
            log(f'DNS обновлены: всего {report["total"]} (базовых {report["curated_count"]}, '
                f'RussiaFancyLists +{report["fancy_added"]}, только Google {report["fancy_skipped_google"]}, '
                f'недоступно {report["fancy_unreachable"]}).')
            for warning in report['warnings']:
                log(f'Предупреждение: {warning}')
            return 0
        if args.command == 'watch':
            log('DNS-провайдеры: ' + ', '.join(p[0] for p in providers))
            monitor = None
            if not args.no_region_switch:
                owner = pwd.getpwuid(int(os.environ.get('SUDO_UID', os.getuid())))
                path = args.log_file or Path(owner.pw_dir) / 'Library/Logs/Antigravity/language_server.log'
                monitor = RegionLog(path)
                log('Смена выхода по новым региональным отказам включена; повторяй запрос после применения нового плана.')
                if not path.exists():
                    log('Лог Antigravity пока не найден; ожидаю его появления.')
            watch(hosts, PROFILES[args.profile], args.path, args.interface, args.interval,
                  args.cycles, providers, monitor, stop_file=args.stop_file)
            return 0
        network = Network.capture(args.path, args.interface)
        log(f'Режим {network.mode}; DNS через {network.physical}; системные настройки не меняются.')
        log('DNS-провайдеры: ' + ', '.join(p[0] for p in providers))
        planner = Planner(PROFILES[args.profile], network, providers)
        if args.command == 'plan':
            plan = planner.discover(hosts.pins())
            print(json.dumps(plan, indent=2))
            log('Это кандидаты по TLS/API-пробам. Генерация с аккаунтом не проверена.')
            return 0
        pins = hosts.pins()
        if not pins:
            log('Пинов нет. Используется обычный DNS/VPN; проверять пины нечего.')
            return 0
        results = parallel(lambda item: (item, probe(*item, network)), list(pins.items()))
        for (domain, ip), (ok, elapsed, reason) in results:
            log(f'{domain} {ip}: {reason}')
        return 0 if planner.healthy(pins) else 1
    except Cancelled as exc:
        log(str(exc))
        return 0
    except KeyboardInterrupt:
        log('Остановлено пользователем.')
        return 130
    except (Failure, OSError) as exc:
        log(f'ОШИБКА: {exc}')
        return 1


if __name__ == '__main__':
    sys.exit(main())
