"""Read-only inspection. Marker presence is not proof that a patch is needed."""
from pathlib import Path
import plistlib


def marker_counts(path):
    counts = [0, 0]
    markers = (b'ineligible', b'inexigible')
    tail = b''
    with path.open('rb') as stream:
        while chunk := stream.read(1024 * 1024):
            data = tail + chunk
            for index, marker in enumerate(markers):
                counts[index] += data.count(marker) - tail.count(marker)
            tail = data[-9:]
    return counts


def inspect(applications=Path('/Applications')):
    lines = []
    for name, relative in (
        ('Antigravity.app', 'Contents/Resources/bin/language_server'),
        ('Antigravity IDE.app', 'Contents/Resources/app/extensions/antigravity/bin/language_server_macos_arm'),
    ):
        app = applications / name
        if not app.exists():
            continue
        try:
            with (app / 'Contents/Info.plist').open('rb') as stream:
                info = plistlib.load(stream)
            original, patched = marker_counts(app / relative)
            state = ('есть маркеры прежнего патча' if patched and not original else
                     'смешанные маркеры — состояние неизвестно' if patched else
                     'маркеров патча нет' if original else 'сигнатура неизвестна')
            lines.append(f'{name}: {info.get("CFBundleShortVersionString", "неизвестная версия")} — {state}.')
        except (OSError, ValueError, plistlib.InvalidFileException) as exc:
            lines.append(f'{name}: не удалось проверить ({type(exc).__name__}).')
    if not lines:
        lines.append('Antigravity не найден в папке «Программы».')
    lines += [
        '', 'Что делать:',
        '1. Включи DNS, дождись применённых пинов и открой Antigravity.',
        '2. Проверь новый запрос модели в приложении.',
        'User location is not supported — серверный региональный отказ: проверь другой DNS/выход.',
        'Ineligible при входе — повод отдельно исследовать клиентскую проверку. Одних маркеров в бинарнике недостаточно.',
        '', 'Сторонний патчер заменяет ineligible → inexigible и переподписывает приложение. '
        'Для старой IDE также меняет JS авторизации. Подтверждённая в его README macOS-проверка Desktop — до 2.19.1; '
        'это не подтверждает совместимость новых версий.',
        'Автопатч не выполняется. Файлы Antigravity и подпись не изменены.'
    ]
    return '\n'.join(lines)
