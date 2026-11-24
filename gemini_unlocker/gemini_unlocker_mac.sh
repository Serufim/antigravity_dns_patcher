#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PYTHON=$(command -v python3 || true)
if [ -z "$PYTHON" ]; then
  echo 'Нужен Python 3.10+.' >&2
  exit 1
fi
if [ "$#" -eq 0 ]; then
  set -- watch --path auto
fi
case "$1" in
  watch|recover)
    if [ "$(id -u)" -ne 0 ]; then
      echo 'Для пинов Gemini нужен пароль администратора. Введи его локально.'
      exec sudo "$PYTHON" "$ROOT/gemini_dns.py" "$@"
    fi ;;
esac
exec "$PYTHON" "$ROOT/gemini_dns.py" "$@"
