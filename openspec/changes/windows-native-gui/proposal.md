# Proposal

## Why

AG unlock (релиз 2.0.0) сейчас существует только в виде нативного SwiftUI-приложения и Python CLI для macOS. Пользователям Windows (включая сценарий работы с одним и тем же аккаунтом Antigravity на Mac и Windows ПК) требуется аналогичное лёгкое нативное GUI-приложение с полным паритетом функций, автоматическим тестированием и сборкой через GitHub Actions без необходимости локального Windows-окружения для разработки.

## What Changes

- Добавить нативный Windows-клиент AG unlock на базе C# / .NET 8 (WPF) с полным функциональным паритетом относительно macOS GUI 2.0.0 (`gui/`), в отдельной директории `windows/`.
- Реализовать кроссплатформенное ядро `AGUnlock.Core`: парсинг и валидацию DNS wire (RFC 1035), DoH-запросы, строгие TLS/API-пробы с проверкой peer IP и SNI без зависимости от внешних утилит, фильтрацию Google IP ranges и публичных IPv4, сетевые снимки и проверку маршрутов Windows, управление списком провайдеров и онлайн-синхронизацию (`providers.json` + `RussiaFancyLists`), мониторинг региональных ошибок в логах Antigravity и цикл наблюдения (`watch`).
- Реализовать узкий привилегированный помощник `AGUnlock.HostsHelper`: безопасное атомарное редактирование блока `AG_UNLOCKER_HOSTS_BEGIN/END` в `%SystemRoot%\System32\drivers\etc\hosts`, блокировки, резервные копии, токены сеанса, сброс DNS-кэша Windows и опциональную службу Windows (`AGUnlockHostsService`) для работы без повторных запросов UAC.
- Добавить набор автономных модульных и интеграционных тестов `AGUnlock.Tests` (xUnit) для проверки протокола, логики, транзакций hosts и IPC без изменения системных файлов.
- Настроить CI/CD workflow в GitHub Actions (`.github/workflows/windows-build.yml`) на `windows-latest` для прогона тестов, публикации single-file `.exe` (`win-x64`) и сборки релизного `.zip`-архива.
- Добавить документацию `windows/README.md` и ссылку на неё в корневом `README.md`.
- Существующий код macOS (`gui/`, `ag_dns.py`, `tests/`, `gemini_unlocker/`) остаётся без изменений.

## Capabilities

### New Capabilities

- `windows-dns-engine`: Кроссплатформенный DNS/DoH-движок, TLS/API-пробы, сетевой мониторинг Windows, хранилище провайдеров, онлайн-синхронизация и мониторинг лога региональных ошибок Antigravity.
- `windows-hosts-helper`: Узкий привилегированный менеджер `hosts` для Windows с поддержкой разового UAC-запуска и опциональной службы Windows без повторного UAC.
- `windows-gui-app`: Нативное WPF-приложение `AG unlock` для Windows с полным паритетом интерфейса и сценариев работы macOS GUI 2.0.0.
- `windows-ci-packaging`: Автоматическая сборка, тестирование, упаковка `win-x64` single-file `.exe` через GitHub Actions и пользовательская документация.

### Modified Capabilities

<!-- Существующих спецификаций в openspec/specs/ нет; текущая реализация macOS не изменяется. -->

## Impact

- Новые файлы в `windows/` (`AGUnlock.sln`, `src/AGUnlock.Core/`, `src/AGUnlock.HostsHelper/`, `src/AGUnlock.App/`, `tests/AGUnlock.Tests/`, `windows/README.md`) и `.github/workflows/windows-build.yml`.
- Минимальное обновление корневого `README.md` (ссылка на Windows-версию после реализации).
- Системные API Windows: Win32 IP Helper (`GetBestInterfaceEx`), `dnsapi.dll` (`DnsFlushResolverCache`), Windows Service Control Manager, Named Pipes с DACL, UAC (`runas`).
- Никаких изменений в существующих macOS-компонентах, бинарниках Antigravity или пользовательских профилях.
