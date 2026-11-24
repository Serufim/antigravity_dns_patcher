#!/usr/bin/env python3
"""Standalone Gemini macOS DNS manager; snapshot of the tested AG DNS engine."""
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
from pathlib import Path
import re
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time
import uuid

BEGIN = '# GEMINI_UNLOCKER_HOSTS_BEGIN'
END = '# GEMINI_UNLOCKER_HOSTS_END'
# Native production API and web entrypoint found in installed Gemini 1.135.1.1291.
# webchannel-robinfrontend is not advertised by the tested proxy DNS services.
GEMINI_DOMAINS = ('gemini.google.com', 'robinfrontend-pa.googleapis.com')
PROFILES = {'native': GEMINI_DOMAINS, 'web': ('gemini.google.com',)}
DOMAINS = set(GEMINI_DOMAINS)
# Bootstrap addresses only. Proxy IPs are always obtained from DNS.
DOH_PATHS = {'s1.ntgw-relay.site': '/dns-query/u10054'}
PROVIDERS = (
    # User-supplied personalized DoH endpoint; DoT uses a different hostname.
    ('s1.ntgw-relay.site', ('170.168.76.52',)),
    # https://dns.dagami.ru/ — main and spare DoH checked 2026-11-18.
    ('dns.dagami.ru', ('48.102.213.179',)),
    ('test-dns.dagami.ru', ('45.86.72.85',)),
    ('dns.dns-ai.ru', ('194.87.196.13', '45.151.102.219', '185.251.90.181')),
    ('dns.geohide.ru', ('37.230.192.51', '45.155.204.190')),
    # Provider sources and Gemini checks documented in README.md.
    ('dns.zapret.moe', ('83.217.211.149',)),
    ('dns.malw.link', ('164.5.224.81', '179.254.166.171')),
    ('eu.geohide.ru', ('143.20.64.192', '5.175.161.3', '37.221.93.128',
                       '5.175.161.40', '37.221.93.141', '31.25.239.132', '45.13.237.213')),
    ('us.geohide.ru', ('192.255.159.241', '192.255.159.240', '192.3.233.253',
                       '107.175.76.134')),
)
REFERENCES = (
    ('dns.google', ('8.8.8.8', '8.8.4.4')),
    ('cloudflare-dns.com', ('1.1.1.1', '1.0.0.1')),
)


class Failure(Exception):
    pass


class Cancelled(Failure):
    pass


def log(message):
    print(f'[{time.strftime("%H:%M:%S")}] {message}', flush=True)


def run(args, timeout=10):
    try:
        p = subprocess.run(args, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Failure(f'{args[0]}: {type(exc).__name__}') from exc
    if p.returncode:
        raise Failure(f'{args[0]}: exit {p.returncode}')
    return p.stdout.decode(errors='replace')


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
        if '/dns-query' in url and '?dns=' in url:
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


def resolve(domain, provider, network):
    # Refresh resolver addresses via independent DoH, bypassing system hosts pins.
    # Static bootstrap remains available when both reference services fail.
    host, addresses = provider
    if host not in {p[0] for p in REFERENCES}:
        fresh = set()
        for reference in REFERENCES:
            fresh.update(resolve_wire(host, reference, network))
        if fresh:
            addresses = tuple(sorted(fresh))
    return resolve_wire(domain, (host, addresses), network)


def resolve_wire(domain, provider, network):
    host, addresses = provider
    ident = int.from_bytes(os.urandom(2), 'big')
    query = base64.urlsafe_b64encode(dns_query(domain, ident)).decode().rstrip('=')
    for ip in addresses:
        try:
            path = DOH_PATHS.get(host, '/dns-query')
            reply = curl(f'https://{host}{path}?dns={query}', network.physical, (host, ip))
            if reply.code != 200 or reply.content_type.split(';')[0].lower() != 'application/dns-message':
                continue
            result = dns_answers(reply.body, domain, ident)
            if result:
                return result
        except Failure:
            continue
    return []


def probe(domain, ip, network, stable=False):
    """TLS/HTTP reachability only; a successful response is NOT a generation test."""
    try:
        samples = []
        for attempt in range(3 if stable else 1):
            r = curl('https://' + domain + '/', network.probe_interface, (domain, ip))
            if r.peer != ip:
                raise Failure('peer IP отличается от кандидата')
            allowed = (200, 301, 302, 303, 307, 308) if domain == 'gemini.google.com' else (200, 404)
            if r.code not in allowed:
                raise Failure(f'HTTP {r.code}: транспортная проверка не пройдена')
            samples.append(r.elapsed)
            if stable and attempt != 2:
                time.sleep(.5)
        return True, max(samples), 'TLS/HTTP доступен; ответ Gemini с аккаунтом не проверен'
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
def locked(path):
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise Failure('Другой процесс уже выполняет эту операцию') from exc
        yield
    finally:
        os.close(fd)


class Hosts:
    def __init__(self, path):
        self.path = Path(path).absolute()
        self.lock = Path(str(self.path) + '.ag-v3.lock')
        self.watch_lock = Path(str(self.path) + '.gemini-v1.watch')
        self.control = Path(str(self.path) + '.gemini-v1.session')
        self.backup = Path(str(self.path) + '.gemini-v1.backup')

    def read(self):
        if self.path.is_symlink() or not self.path.is_file():
            raise Failure('Hosts должен быть обычным файлом')
        return self.path.read_bytes()

    def pins(self):
        return split_hosts(self.read())[1]

    def token(self):
        try:
            return self.control.read_text()
        except FileNotFoundError:
            return ''

    def begin(self):
        with locked(self.lock):
            token = str(uuid.uuid4())
            atomic_write(self.control, token.encode())
            # Never inherit stale pins from a previous session / a different network.
            self._write({})
            return token

    def write(self, pins, token):
        with locked(self.lock):
            if self.token() != token:
                raise Cancelled('Сеанс остановлен командой recover')
            self._write(pins)

    def recover(self):
        with locked(self.lock):
            atomic_write(self.control, b'')  # Cancels an active watch before it can reapply.
            self._write({})

    def finish(self, token):
        with locked(self.lock):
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
                    run(args)
                except Failure:
                    log('Не удалось сбросить DNS-кэш; требуется перезапуск приложения.')


def parallel(function, values):
    with ThreadPoolExecutor(max_workers=6) as pool:
        return list(pool.map(function, values))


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
        reply = curl('https://www.gstatic.com/ipranges/goog.json', net.physical)
        try:
            if reply.code != 200:
                raise ValueError('HTTP')
            ranges = [ipaddress.ip_network(x['ipv4Prefix']) for x in json.loads(reply.body)['prefixes']
                      if 'ipv4Prefix' in x]
            if not ranges:
                raise ValueError('empty')
        except (ValueError, KeyError, TypeError) as exc:
            raise Failure('Нет проверенного списка Google IP ranges') from exc
        jobs = [(d, p) for d in self.domains for p in self.providers + REFERENCES]
        answers = parallel(lambda job: (job[0], job[1][0], resolve(*job, net)), jobs)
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


class Controller:
    """Withdraw on failure. There is no 'keep last broken pins' state."""
    def __init__(self, hosts, token, planner):
        self.hosts, self.token, self.planner = hosts, token, planner
        self.last_discovery = 0.0

    def tick(self, now):
        if self.hosts.token() != self.token:
            raise Cancelled('Сеанс отменён')
        pins = self.hosts.pins()
        if not self.planner.network.unchanged():
            self.hosts.write({}, self.token)
            raise Failure('Сеть изменилась; пины сняты. Ожидаю подходящий маршрут.')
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
        self.last_discovery = now
        log('Применён план: ' + ', '.join(f'{d} → {ip}' for d, ip in plan.items()))
        log('Проверь запрос в Gemini; при старых соединениях перезапусти приложение.')


def watch(hosts, domains, mode, interface, interval, cycles=0, providers=None):
    with locked(hosts.watch_lock):
        token = hosts.begin()
        controller, failures, count = None, 0, 0
        try:
            while not cycles or count < cycles:
                count += 1
                if hosts.token() != token:
                    raise Cancelled('Остановлено восстановлением')
                try:
                    network = Network.capture(mode, interface)
                    if controller is None or controller.planner.network != network:
                        hosts.write({}, token)
                        rejected = controller.planner.rejected if controller else set()
                        planner = Planner(domains, network, providers)
                        planner.rejected.update(rejected)
                        controller = Controller(hosts, token, planner)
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
                # Small sleep slices make recover cancellation responsive.
                until = time.monotonic() + delay
                while time.monotonic() < until:
                    if hosts.token() != token:
                        raise Cancelled('Остановлено восстановлением')
                    time.sleep(min(1, max(0, until - time.monotonic())))
        finally:
            hosts.finish(token)
            log('Сеанс завершён; его DNS-пины сняты.')


def status(hosts):
    pins = hosts.pins()
    print('Управляемые пины:', json.dumps(pins, ensure_ascii=False) if pins else 'нет')
    print('Маршрут:', route())
    print('Запись hosts:', 'доступна' if os.access(hosts.path, os.W_OK) else 'нужен sudo')
    print('Проверка доступности API не подтверждает доступ к генерации.')


def main(argv=None):
    parser = argparse.ArgumentParser(description='DNS-пины только для Gemini на macOS')
    parser.add_argument('command', choices=('status', 'plan', 'watch', 'recover'))
    parser.add_argument('--profile', choices=PROFILES, default='native')
    parser.add_argument('--path', choices=('auto', 'vpn', 'direct'), default='auto')
    parser.add_argument('--interface')
    parser.add_argument('--hosts', type=Path, default=Path('/etc/hosts'))
    parser.add_argument('--provider', action='append', choices=[p[0] for p in PROVIDERS])
    parser.add_argument('--interval', type=int, default=15)
    parser.add_argument('--cycles', type=int, default=0)
    args = parser.parse_args(argv)
    if not 5 <= args.interval <= 300 or not 0 <= args.cycles <= 10000:
        parser.error('interval: 5..300; cycles: 0..10000')
    providers = tuple(p for p in PROVIDERS if not args.provider or p[0] in args.provider)
    hosts = Hosts(args.hosts)
    def stop(signum, frame):
        raise KeyboardInterrupt
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, stop)
    try:
        if args.command == 'recover':
            hosts.recover()
            log('Пины Gemini сняты; сеанс Gemini отменён.')
        elif args.command == 'status':
            status(hosts)
        elif args.command == 'plan':
            net = Network.capture(args.path, args.interface)
            log(f'Режим {net.mode}; DNS через {net.physical}; системные настройки не меняются.')
            print(json.dumps(Planner(PROFILES[args.profile], net, providers).discover(hosts.pins()), indent=2))
            log('Это транспортная проверка. Отправь запрос в Gemini для проверки доступа аккаунта.')
        else:
            log('Слежение за транспортом Gemini включено. Терминал должен оставаться открытым.')
            watch(hosts, PROFILES[args.profile], args.path, args.interface, args.interval, args.cycles, providers)
        return 0
    except Cancelled as exc:
        log(str(exc))
        return 0
    except KeyboardInterrupt:
        log('Сеанс остановлен.')
        return 130
    except (Failure, OSError) as exc:
        log(f'ОШИБКА: {exc}')
        return 1


if __name__ == '__main__':
    sys.exit(main())
