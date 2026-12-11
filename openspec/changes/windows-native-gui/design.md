# Design

## Context

См. `proposal.md` (Why & What Changes) и спецификации в `specs/*/spec.md`.
Текущая реализация `AG unlock` 2.0.0 нацелена исключительно на macOS (`gui/` на SwiftUI/Swift + `ag_dns.py` на Python с вызовами `/usr/bin/curl`, `/sbin/route`, `osascript`, `/etc/sudoers.d`, `dscacheutil`).
В среде разработки используется macOS без установленного `.NET SDK`, но репозиторий размещён на GitHub, что позволяет выполнять сборку, тесты и упаковку релизов на раннерах `windows-latest` через GitHub Actions.

## Goals / Non-Goals

**Goals:**
- Полный функциональный и UX-паритет Windows-приложения с macOS `AG unlock` 2.0.0.
- Чёткое разделение непривилегированного ядра/GUI и узкого привилегированного менеджера `hosts`.
- 100% автономное тестирование ядра и транзакций `hosts` в `AGUnlock.Tests` без зависимости от реального `%SystemRoot%\System32\drivers\etc\hosts` и внешней сети.
- Однофайловая переносимая сборка `win-x64` без требования заранее установленного .NET Runtime у конечного пользователя.

**Non-Goals:**
- Изменение существующих macOS-компонентов (`gui/`, `ag_dns.py`, `tests/`) или портирование `gemini_unlocker/`.
- Патчинг бинарников/JS Antigravity, обход подписи или изменение системной таблицы маршрутизации.
- Покупка сертификата подписи кода (EV/OV Authenticode) на данном этапе.

## Decisions

### 1. Стек: C# / .NET 8 (WPF) + раздельная структура `AGUnlock.sln`
- **Решение**: Разделить решение на `AGUnlock.Core` (`net8.0`), `AGUnlock.HostsHelper` (`net8.0-windows`), `AGUnlock.App` (`net8.0-windows`, WPF) и `AGUnlock.Tests` (`net8.0`).
- **Почему**: WPF даёт нативный Windows-интерфейс без внешних рантаймов и меньшее число ложных срабатываний антивирусов по сравнению с PyInstaller/Electron. Выделение `AGUnlock.Core` в `net8.0` позволяет тестировать DNS wire, провайдеров, парсеры и логику `hosts` кроссплатформенно и быстро.
- **Альтернативы**:
  - *Rust + egui/Slint*: компактнее бинарник, но сложнее поддержка системного Win32 UI, Windows Service/Named Pipe ACL и интеграция с привычными инструментами Windows.
  - *Python + PyInstaller + Tkinter/PySide*: значительно больший размер, частые ложные срабатывания Windows Defender.

### 2. HTTP/2 DoH и TLS/API-пробы через `SocketsHttpHandler` вместо `curl.exe`
- **Решение**: Использовать `System.Net.Http.SocketsHttpHandler` с:
  - `UseProxy = false` (полный обход системного и environment proxy);
  - `ConnectCallback`: открывает TCP `Socket` напрямую к целевому IPv4 (с привязкой к локальному source IP физического интерфейса при `direct`-режиме);
  - `SslStream.AuthenticateAsClientAsync(SslClientAuthenticationOptions { TargetHost = domain })` с проверкой системного хранилища сертификатов Windows и верификацией `RemoteEndPoint` (peer IP == candidate IP);
  - HTTP/2 (`HttpVersion.Version20`) для DoH (`?dns=...`, `accept: application/dns-message`) и API-проб.
- **Почему**: Устраняет зависимость от наличия/версии `curl.exe`, исключает парсинг текстового вывода и даёт полный контроль над SNI, peer IP, отменой (`CancellationToken`) и моками в тестах через `HttpMessageHandler`.
- **Альтернативы**: Запуск `curl.exe` как дочернего процесса (медленнее, сложнее отмена, риск различий в сборках curl на старых Windows 10).

### 3. Двухрежимное повышение привилегий (UAC по требованию + опциональная служба Windows)
- **Решение**:
  - **По умолчанию (без установки)**: GUI запускает `AGUnlock.HostsHelper.exe` с `Verb = "runas"` (`UseShellExecute = true`). Поскольку `UseShellExecute = true` не поддерживает перенаправление `StandardOutput`/`StandardError`, передаётся путь `--result-file <temp_path>`, куда помощник атомарно записывает JSON `{ exitCode, stdout, stderr }`.
  - **Опционально («Настроить без UAC (1 раз)»)**: Команда `install-service` (с разовым UAC) копирует `AGUnlock.HostsHelper.exe` в `%ProgramFiles%\AG unlock\AGUnlock.HostsHelper.exe` (защищённая от записи обычным пользователем папка) и регистрирует службу `AGUnlockHostsService`. Служба слушает Named Pipe `\\.\pipe\AGUnlockHostsV1` с явным `PipeSecurity` DACL: доступ разрешён только `LocalSystem`, `Administrators` и SID пользователя, установившего службу.
- **Почему**: Полный аналог модели macOS (`osascript` по умолчанию + `/Library/PrivilegedHelperTools` с `sudoers` без пароля). Пользователь не обязан устанавливать службу, если предпочитает разовые запросы UAC.
- **Альтернативы**: Запуск всего GUI с манифестом `requireAdministrator` (нежелательно: тогда сеть, логи и браузер/процесс Antigravity запускались бы с правами администратора).

### 4. Сетевые снимки, проверка маршрутов и сброс DNS-кэша Windows
- **Решение**:
  - Снимок сети (`NetworkSnapshot`): определение default-интерфейса и физического (не туннельного) интерфейса через `NetworkInterface.GetAllNetworkInterfaces()` и таблицу маршрутизации (`GetIpForwardTable` / IP Helper API P/Invoke `iphlpapi.dll`), с распознаванием туннельных адаптеров (TAP/TUN, WireGuard, OpenVPN, PPP, Cisco/AnyConnect, vEthernet/Wintun).
  - Проверка маршрута до конкретного IPv4 (`routeMatches`): Win32 `GetBestInterfaceEx` (`iphlpapi.dll`) проверяет, что ОС маршрутизирует пакет к `ip` через ожидаемый интерфейс.
  - Сброс DNS-кэша: P/Invoke `DnsFlushResolverCache` из `dnsapi.dll` с fallback на `ipconfig /flushdns`.

### 5. Безопасная работа с `hosts` на Windows
- **Решение**:
  - Проверка отсутствия reparse points (`FileAttributes.ReparsePoint`) на `hosts`, `.ag-v3.lock`, `.ag-v3.session`, `.ag-v3.backup`.
  - Эксклюзивная блокировка через открытие `<hosts>.ag-v3.lock` с `FileShare.None` и ретраями до 3 секунд.
  - Запись через временный файл в той же директории + `File.Replace` (с коротким backoff-ретраем при `IOException`, если Windows Defender/антивирус кратковременно открыл файл на сканирование) и сохранением ACL исходного `hosts`.

### 6. Поиск логов и бинарников Antigravity на Windows
- **Решение**:
  - Логи (`RegionLogMonitor`): проверять стандартные расположения Antigravity под `%APPDATA%\Antigravity\logs\...\language_server.log` и `%LOCALAPPDATA%\Antigravity\logs\...\language_server.log` (с выбором наиболее свежего `language_server.log`).
  - Диагностика и запуск (`Открыть Antigravity` / `Диагностика Antigravity`): проверять `%LOCALAPPDATA%\Programs\Antigravity\Antigravity.exe` и `%ProgramFiles%\Antigravity\Antigravity.exe`, читать версию из `FileVersionInfo` и сканировать бинарник language server на маркеры `ineligible` / `inexigible` только на чтение.

## Risks / Trade-offs

- **[Windows SmartScreen на неподписанных `.exe`]** → Документировать в `windows/README.md` («Подробнее → Выполнить в любом случае»), собирать воспроизводимо через GitHub Actions с SHA256-чексумами.
- **[Блокировка файла `hosts` антивирусом / Windows Defender во время записи]** → Использовать `File.Replace` с короткими ретраями (например, 5 попыток с паузой 50–100 мс) и понятным сообщением об ошибке при стойкой блокировке.
- **[Изменение путей логов или бинарников в новых версиях Antigravity для Windows]** → Реализовать поиск по нескольким кандидатам путей и корректную деградацию («лог пока не найден; ожидаю его появления» / «Antigravity не найден») без падения приложения.
- **[Аварийное завершение (kill / BSOD) с оставленными пинами в `hosts`]** → При следующем запуске GUI сразу читает и отображает текущие пины в `hosts` и позволяет снять их кнопкой «Выключить / восстановить DNS» (или через `AGUnlock.HostsHelper.exe recover`).
