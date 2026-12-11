# AG unlock

Лёгкое нативное приложение для **macOS (Apple Silicon, macOS 13+)** и **Windows 10/11 (x64)**: временные DNS-пины для Antigravity, список своих DoH, проверка каждого источника, автоматическое переключение при сбоях и встроенное обновление с GitHub.

![AG unlock](gui/assets/AG-unlock.png)

## Что нового в v2.1.0

- **Нативный клиент для Windows** (`AGUnlock.App.exe` + `AGUnlock.HostsHelper.exe`, WPF / .NET 8) с полным паритетом функций macOS и опциональной службой без повторного UAC.
- **Умный разбор логов Antigravity** (на обеих ОС):
  - Автоматически переключает DNS-выход при `400 User location is not supported`, при `403 unsupported_location` (ошибка входа) и при обрывах соединения через прокси (`unexpected eof` / `use of closed network connection`).
  - Отличает серверные проблемы Google от поломки DNS и показывает статус прямо в шапке окна:
    - **Зелёный (`✓ Модель ответила`)** — обход работает, получена реальная генерация (`ResponseID`).
    - **Оранжевый (`⚠ Модель перегружена (503)`)** — запрос дошёл до Google, нужно просто выбрать другую модель в чате Antigravity.
    - **Оранжевый (`⚠ Квота аккаунта исчерпана (429)`)** — запрос дошёл до Google, закончились лимиты аккаунта.
- **Защита под Windows:** устойчивость к кратковременным блокировкам `hosts` антивирусом/Windows Defender и точечный сброс DNS-кэша (`DnsFlushResolverCacheEntry_W`).
- **Встроенное автообновление с GitHub:** проверка новых релизов при запуске и раз в 8 часов (+ кнопка **«Проверить обновления»**), сверка `SHA256SUMS.txt` и автоматическое снятие пинов перед перезапуском.

---

## Установка

### macOS (Apple Silicon, macOS 13+)

1. Скачайте `AG-unlock-<версия>-macos-arm64.dmg` из [Releases](https://github.com/Serufim/antigravity_dns_patcher/releases).
2. Откройте образ и перенесите **AG unlock.app** в «Программы».
3. Приложение подписано локально (без Apple Developer ID). При первом запуске macOS может заблокировать открытие: разрешите его в «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть».

### Windows 10/11 (x64)

1. Скачайте установщик `AG-unlock-setup-<версия>-x64.exe` (~2–3 МБ) или портативный `AG-unlock-windows-x64.zip` из [Releases](https://github.com/Serufim/antigravity_dns_patcher/releases).
2. При необходимости установите [.NET 8 Desktop Runtime (x64)](https://dotnet.microsoft.com/en-us/download/dotnet/8.0/runtime) (установщик проверит это сам).
3. В самом приложении доступны системный трей (сворачивание при активном DNS, выход с очисткой `hosts` через меню трея) и галочка **«Запускать вместе с Windows (в трей)»**. Подробнее — в [windows/README.md](windows/README.md).

---

## Как пользоваться

1. При необходимости добавьте свой **DoH URL** (`https://сервер/путь/ключ`). DoT-имена не поддерживаются.
2. Нажмите **«Проверить»** напротив источника или **«Проверить все»** — проверяются DNS, TLS, API и маршрут без записи в `hosts`.
3. Нажмите **«Обновить DNS из сети»**, чтобы подтянуть свежий список публичных DoH (`providers.json` и отфильтрованных кандидатов из `RussiaFancyLists`), не затрагивая ваши личные URL.
4. Выберите источник или «Автоматически — все DNS», нажмите **«Включить»** и подтвердите системный запрос (или включите режим без пароля / UAC).
5. Дождитесь применения плана, перезапустите Antigravity (если клиент был открыт) и отправьте запрос модели.
6. **«Выключить / восстановить DNS»** (или закрытие окна) останавливает наблюдение и снимает пины из `hosts`.

> **Важно:** успешная проверка API не гарантирует доступность генерации для конкретного аккаунта, а ключи сторонних DNS приложение не продлевает. После аварийного завершения откройте приложение и нажмите «Выключить / восстановить DNS».

---

## Обновление приложения

- При запуске и каждые 8 часов приложение само проверяет свежие релизы на GitHub (также доступна кнопка **«Проверить обновления»**).
- Если вышла новая версия, вверху появляется синий баннер **«Доступна версия vX.Y.Z»** с кнопками **«Что нового»** и **«Обновить сейчас»**.
- Перед установкой обновления приложение само снимает активные пины из `hosts`, проверяет контрольную сумму `SHA256SUMS.txt` и перезапускается уже в новой версии.

---

## Режим без постоянного пароля / UAC (опционально)

- **macOS:** кнопка **«Настроить без пароля (1 раз)»** (или команда через **«Скопировать sudo»**):
  ```sh
  sudo "/Applications/AG unlock.app/Contents/Resources/ag-unlock-hosts" install-self "$USER"
  ```
  Устанавливает узкий помощник `/Library/PrivilegedHelperTools/local.antigravity.dns.hosts` и правило `/etc/sudoers.d/ag-unlock` (`0440`, проверяется через `visudo -cf`), разрешающее `NOPASSWD` только для него. Отключается кнопкой **«Отключить режим без пароля»**.
- **Windows:** кнопка **«Настроить без UAC (1 раз)»** копирует `AGUnlock.HostsHelper.exe` в `%ProgramFiles%\AG unlock\` и регистрирует службу `AGUnlockHostsService` (Named Pipe с ACL только для `SYSTEM`, `Administrators` и вашего SID). Отключается кнопкой **«Отключить режим без UAC»**.

Оба помощника умеют редактировать **только** блок `AG_UNLOCKER_HOSTS_BEGIN/END` в `hosts` и **только** для доменов Antigravity с публичными IPv4-адресами, сохраняя чужие строки, права, бэкап и общую блокировку `.ag-v3.lock`.

---

## Источники DNS и RussiaFancyLists

- Встроенные источники: Zapret DNS, Dagami (основной и запасной), GeoHide RU/EU/US, ImMALWARE, Bezmezhau, DNS-AI. Приложение не меняет бинарники Antigravity, подпись, системные маршруты и настройки VPN, не читает OAuth-токены.
- При нажатии **«Обновить DNS из сети»** (или `python3 ag_dns.py sync`) дополнительно подтягивается реестр [`RussiaFancyLists/providers.json`](https://github.com/Noktomezo/RussiaFancyLists/blob/main/src/russiafancylists/config/providers.json): провайдеры, отдающие только обычные Google IP (`comss`, `xbox-dns` и т.п.), отфильтровываются автоматически.
- Личные DNS хранятся локально и в релиз не включаются:
  - macOS: `~/Library/Application Support/AG unlock/` (`antigravity_dns.txt`, `synced_dns.json`)
  - Windows: `%APPDATA%\AG unlock\` (`antigravity_dns.txt`, `synced_dns.json`)

---

## CLI и разработка

- **macOS CLI** (нужны macOS и Python 3.10+, скопируйте `antigravity_dns.example.txt` в `antigravity_dns.txt`):
  ```sh
  bash ag_unlocker_mac.sh plan --path auto
  bash ag_unlocker_mac.sh watch --path auto
  bash ag_unlocker_mac.sh recover
  python3 ag_dns.py sync
  python3 -m unittest discover -s tests -v
  ```
- **Сборка macOS GUI из исходников** (`swiftc`):
  - dev-сборка: `bash gui/build.sh`
  - релизный DMG (`dist/`): `bash gui/release.sh`
- **Сборка Windows GUI из исходников** (.NET 8 SDK на Windows):
  ```powershell
  dotnet restore windows/AGUnlock.sln
  dotnet build windows/AGUnlock.sln -c Release
  dotnet test windows/AGUnlock.sln -c Release
  ```
- Релизы `AG-unlock-windows-x64.zip` и `AG-unlock-<версия>-macos-arm64.dmg` автоматически собираются в GitHub Actions ([.github/workflows/windows-build.yml](.github/workflows/windows-build.yml)).

---

## Нужен ли бинарный патч?

Кнопка **«Диагностика Antigravity»** показывает установленную версию и маркеры прежнего патча (`ineligible` / `inexigible`), не меняя файлы. Автопатч не выполняется: бинарники и подпись Antigravity остаются нетронутыми.
