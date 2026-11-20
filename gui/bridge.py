"""JSON interface for the native macOS UI; delegates network and hosts work to AG DNS."""
import contextlib
import io
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

FROZEN = getattr(sys, 'frozen', False)
ROOT = Path(sys.executable).resolve().parent if FROZEN else Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import ag_dns as ag
try:
    from diagnostics import inspect as inspect_installation
except ModuleNotFoundError:
    from gui.diagnostics import inspect as inspect_installation

CONFIG = ((Path.home() / 'Library/Application Support/AG unlock/antigravity_dns.txt')
          if FROZEN else ROOT / 'antigravity_dns.txt')
if FROZEN:
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    if not CONFIG.exists():
        CONFIG.write_text('# Свои DoH URL: один полный https:// адрес на строку.\n')


def sources():
    return [{'id': p[0], 'url': ag.doh_endpoint(p[0])[1], 'custom': p[0].startswith('https://')}
            for p in ag.load_providers(CONFIG)]


def save(url, remove=False):
    if not url.startswith('https://'):
        raise ValueError('Добавь полный DoH URL: https://сервер/путь')
    ag.doh_endpoint(url)
    text = CONFIG.read_text() if CONFIG.exists() else ''
    lines = text.splitlines()
    if remove:
        lines = [line for line in lines if line.strip() != url]
    elif url not in [line.strip() for line in lines]:
        lines.append(url)
    fd, name = tempfile.mkstemp(dir=CONFIG.parent, prefix='.dns-config-')
    try:
        with os.fdopen(fd, 'w') as stream:
            stream.write('\n'.join(lines) + '\n')
        os.replace(name, CONFIG)
    finally:
        if os.path.exists(name):
            os.unlink(name)
    return sources()


def elevated(command):
    # Password is requested only by macOS, never read by the app.
    script = 'do shell script ' + json.dumps(command, ensure_ascii=False) + ' with administrator privileges'
    result = subprocess.run(['/usr/bin/osascript', '-e', script], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or 'Операция отменена')
    return result.stdout


def main(args):
    action = args[0]
    if action == 'diagnose':
        return {'report': inspect_installation()}
    if action == 'list':
        return sources()
    if action in ('add', 'remove'):
        return save(args[1].strip(), action == 'remove')
    if action == 'status':
        pins = ag.Hosts(Path('/etc/hosts')).pins()
        return {'pins': pins}
    if action == 'probe':
        provider = next(p for p in ag.load_providers(CONFIG) if p[0] == args[1])
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            network = ag.Network.capture('auto', None)
            planner = ag.Planner(ag.PROFILES['desktop'], network, (provider,))
            plan = planner.discover()
            if not planner.healthy(plan):
                raise ag.Failure('План не прошёл итоговую проверку маршрута/API')
        return {'plan': plan, 'log': output.getvalue()}
    if action in ('start', 'stop'):
        engine = [str(ROOT / 'ag-engine')] if FROZEN else [sys.executable, str(ROOT / 'ag_dns.py')]
        command = engine + ['watch' if action == 'start' else 'recover', '--providers-file', str(CONFIG)]
        if action == 'start':
            command += ['--path', 'auto']
            if args[1]:
                command += ['--provider', args[1]]
            # The log was created by this user's GUI, before elevation.
            log = Path(args[2]).resolve()
            if not log.is_file() or log.is_symlink() or log.stat().st_uid != os.getuid():
                raise ValueError('Недоступен файл журнала')
            shell = 'env SUDO_UID=' + str(os.getuid()) + ' ' + shlex.join(command)
            shell += ' > ' + shlex.quote(str(log)) + ' 2>&1'
        else:
            shell = shlex.join(command)
        return {'output': elevated(shell)}
    raise ValueError('Неизвестное действие')


if __name__ == '__main__':
    try:
        print(json.dumps({'ok': True, 'data': main(sys.argv[1:])}, ensure_ascii=False))
    except Exception as exc:
        print(json.dumps({'ok': False, 'error': str(exc)}, ensure_ascii=False))
        sys.exit(1)
