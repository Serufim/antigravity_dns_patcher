#!/bin/bash
# AG DNS v3. Python handles DNS validation, session ownership and recovery.
set -eu
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PYTHON=$(command -v python3 || true)
if [ -z "$PYTHON" ]; then
  echo 'Нужен Python 3.10+ (в этой установке использовался Homebrew Python).' >&2
  exit 1
fi
if [ "$#" -eq 0 ]; then
  printf '%s\n' 'AG DNS v3' \
    '1) Диагностика' '2) Проверить кандидатов (без изменений)' \
    '3) Временные пины и автопроверка через VPN' \
    '4) Временные пины и автопроверка без VPN' \
    '5) Восстановить обычный DNS / снять пины' '0) Выход'
  read -r choice || exit 0
  case "$choice" in
    1) set -- status ;;
    2) set -- plan ;;
    3) set -- watch --path vpn ;;
    4) set -- watch --path direct ;;
    5) set -- recover ;;
    0) exit 0 ;;
    *) echo 'Неизвестный пункт' >&2; exit 2 ;;
  esac
fi
case "$1" in
  watch|recover|--dns-auto|--dns-revert|--recover)
    HELPER='/Library/PrivilegedHelperTools/local.antigravity.dns.hosts'
    if [ "$(id -u)" -ne 0 ] && [ "${AG_NO_ELEVATE:-}" != 1 ]; then
      if [ "${AG_HOSTS:-/etc/hosts}" = "/etc/hosts" ] && [ -x "$HELPER" ] && /usr/bin/sudo -n "$HELPER" --version >/dev/null 2>&1; then
        exec "$PYTHON" "$ROOT/ag_dns.py" "$@"
      fi
      echo 'Для hosts нужны права администратора. Пароль вводится локально.'
      exec sudo env "AG_PROFILE=${AG_PROFILE:-desktop}" "AG_PATH=${AG_PATH:-auto}" \
        "AG_INTERFACE=${AG_INTERFACE:-}" "AG_HOSTS=${AG_HOSTS:-/etc/hosts}" \
        "$PYTHON" "$ROOT/ag_dns.py" "$@"
    fi ;;
  --dns-apply|--dns-repair|--watch)
    echo 'Старый режим удалён. Используй watch для временных пинов или recover для восстановления.' >&2
    exit 2 ;;
esac
exec "$PYTHON" "$ROOT/ag_dns.py" "$@"
