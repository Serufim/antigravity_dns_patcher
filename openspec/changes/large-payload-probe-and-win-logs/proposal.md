# Proposal

## Why

На Windows (даже при одинаковом с macOS DoH-провайдере) новые короткие диалоги в Antigravity работают, а старые диалоги с разросшимся контекстом обрываются ошибкой `Post "https://daily-cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse": EOF`. Текущая проба отправляет лишь 2 байта `"{}"` в `loadCodeAssist`, поэтому прокси или сетевой путь Windows (MTU, буферы, DPI/Zapret), рвущие многопакетные `POST`-запросы, проходят проверку как «здоровые»; кроме того, `RegionLogMonitor` на Windows ищет только `%APPDATA%\Antigravity\logs\language_server*.log` и не находит логи Antigravity IDE (`Antigravity*\logs\*\ls-main.log`) и CLI (`~/.gemini/antigravity-cli/log/cli-*.log`).

## What Changes

- Добавить многопакетную пробу крупного `POST`-запроса (~64 КБ) на `daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` в `AGUnlock.Core` (Windows) и `gui/Engine.swift` (macOS), чтобы ещё на этапе проверки и выбора плана отбрасывать прокси/маршруты, которые рвут большие запросы (`EOF`), с явной диагностикой причины.
- Расширить поиск логов Antigravity на Windows (`RegionLogMonitor.cs`) на все папки `Antigravity*` в `%APPDATA%` и `%LOCALAPPDATA%` (`language_server*.log`, `ls-main.log`) и логи CLI (`%USERPROFILE%\.gemini\antigravity-cli\log\cli-*.log`), а также выводить путь найденного лога в «Журнал сеанса».
- Сократить grace period реакции на обрыв прокси (`ProxyDropped`: `EOF` / `closed network connection`) с 30 секунд до 5 секунд на обеих ОС, сохраняя 30 секунд для регионального отказа (`RegionBlocked`).
- Расширить «Диагностику Antigravity» на Windows: показывать активный путь лога, переменные прокси (`HTTP_PROXY`/`HTTPS_PROXY`), а также MTU и наличие IPv6 на активном сетевом адаптере.

## Capabilities

### New Capabilities

- `large-payload-probing`: Многопакетная (~64 КБ) анонимная `POST`-проба `daily-cloudcode-pa.googleapis.com` для выявления обрывов крупных запросов (`EOF` / MTU / DPI) до применения пинов.
- `windows-log-and-network-diagnostics`: Полное обнаружение логов Antigravity (Desktop, IDE, CLI) на Windows, быстрая 5-секундная реакция на `ProxyDropped` и расширенная диагностика сети Windows (MTU, IPv6, прокси-переменные, путь лога).

### Modified Capabilities

<!-- Существующих спецификаций в openspec/specs/ нет. -->

## Impact

- Windows: `windows/src/AGUnlock.Core/DnsEngine.cs`, `DirectHttpClient.cs`, `RegionLogMonitor.cs`, `AntigravityDiagnostics.cs`, `WindowsNetworkProvider.cs`, `windows/src/AGUnlock.App/MainViewModel.cs`, `windows/tests/AGUnlock.Tests/`.
- macOS: `gui/Engine.swift`, `gui/App.swift`.
- Версия релиза после реализации: `2.1.2`.
