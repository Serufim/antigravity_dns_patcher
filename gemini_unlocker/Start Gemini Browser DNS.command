#!/bin/bash
set -eu
cd "$(dirname "$0")"
printf '%s\n' 'DNS для сайта Gemini. Оставь терминал открытым.' 'После применения плана полностью перезапусти Яндекс Браузер и открой https://gemini.google.com/.' 'Ctrl-C снимает пины. Не запускай одновременно другой watch Gemini.'
bash ./gemini_unlocker_mac.sh watch --profile web --path auto
