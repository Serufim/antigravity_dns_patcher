# AG unlock

Лёгкое нативное приложение для macOS: временные DNS-пины для Antigravity, список своих DoH, проверка каждого источника и автоматическое переключение при сбоях.

![AG unlock](gui/assets/AG-unlock.png)

## Установка

Скачайте DMG из [Releases](https://github.com/Serufim/antigravity_dns_patcher/releases), откройте его и перенесите **AG unlock.app** в «Программы». Релиз 2.0.0 — 100% нативное Swift-приложение для **Apple Silicon, macOS 13+** (без Python и PyInstaller внутри `.app`).

> **Для Windows 10/11 (x64):** нативный клиент `AGUnlock.App.exe` (WPF / .NET 8) и инструкция по сборке и запуску находятся в [windows/README.md](windows/README.md).

Приложение подписано локально, без Apple Developer ID и нотариализации. macOS может заблокировать первое открытие: разрешите его в «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть», если доверяете скачанному релизу.

## Использование

1. При необходимости добавьте свой **DoH URL** (`https://сервер/путь/ключ`). DoT-имена не поддерживаются.
2. Нажмите «Проверить» напротив источника или **«Проверить все»** — проверяются DNS, TLS, API и маршрут, без записи в hosts (отображается задержка или причина отказа).
3. Нажмите **«Обновить DNS из сети»**, чтобы подтянуть свежий список публичных DoH (`providers.json` и отфильтрованных кандидатов из `RussiaFancyLists`), не затрагивая ваши личные URL.
4. Выберите источник или автоматический поиск, нажмите «Включить» и подтвердите системный запрос macOS (или включите режим без пароля, см. ниже).
5. Дождитесь применения плана, перезапустите Antigravity и отправьте запрос модели.
6. **«Выключить / восстановить DNS»** мгновенно прерывает активный поиск/наблюдение, снимает пины и отменяет сеанс. При обычном закрытии окна приложение также выполняет восстановление.

Успешная проверка API не гарантирует доступность генерации для аккаунта. Ключи DNS приложение не продлевает. После аварийного завершения откройте приложение и выполните восстановление.

Встроенные источники: Zapret DNS (обновлён под Cloudflare bootstrap), Dagami (основной и запасной), GeoHide RU/EU/US, Malw, Bezmezhau, DNS-AI. Их доступность зависит от сети. Все кандидаты проходят проверки перед применением. Приложение не меняет бинарники Antigravity, подпись приложения, маршруты и настройки VPN, не читает OAuth-токены и не отправляет платные запросы генерации.

Личные DNS в релиз не включены. В установленном приложении список хранится в `~/Library/Application Support/AG unlock/antigravity_dns.txt`, а синхронизированные из сети публичные DNS — отдельно в `~/Library/Application Support/AG unlock/synced_dns.json`. Журнал содержит адреса DNS: не публикуйте его, если URL содержит персональный ключ.

## Режим без постоянного ввода пароля (опционально)

По умолчанию macOS запрашивает пароль администратора для записи `/etc/hosts`. В верхней панели приложения есть кнопка **«Настроить без пароля (1 раз)»** (либо можно настроить вручную одной командой через **«Скопировать sudo»**):

```sh
sudo "/Applications/AG unlock.app/Contents/Resources/ag-unlock-hosts" install-self "$USER"
```

- Устанавливается минимальный нативный помощник `/Library/PrivilegedHelperTools/local.antigravity.dns.hosts` (`root:wheel`, `0755`) и правило `/etc/sudoers.d/ag-unlock` (`0440`, проверяемое через `visudo -cf`), разрешающее `NOPASSWD` **только** для этого бинарника.
- Помощник жёстко ограничен: он умеет редактировать **только** блок `AG_UNLOCKER_HOSTS_BEGIN/END` в `/etc/hosts`, **только** для 3 доменов Antigravity и публичных IPv4-адресов, с сохранением чужих строк, прав, бэкапа и общей блокировки `.ag-v3.lock` (совместимой с `gemini_unlocker`).
- Остальной движок (DoH-запросы, TLS/API-пробы, наблюдение за логами) работает внутри `.app` от обычного пользователя. CLI (`bash ag_unlocker_mac.sh watch` / `recover`) также автоматически использует этого помощника, когда он установлен.
- Кнопка **«Отключить режим без пароля»** в любой момент полностью удаляет и бинарник помощника, и правило `/etc/sudoers.d/ag-unlock`.

## Обновление публичных DNS и проверка RussiaFancyLists (23.11.2026)

Изучен репозиторий [Noktomezo/RussiaFancyLists](https://github.com/Noktomezo/RussiaFancyLists):

- Их готовые `lists/hosts/smart.hosts`, `combined.hosts` и публичный DoH `https://ys39tfku2v.cloudflare-gateway.com/dns-query` **не подходят** для Antigravity Desktop (`daily-cloudcode-pa.googleapis.com` отсутствует в списках и резолвится в обычный IP Google `172.217.112.4`; проксируется только `generativelanguage.googleapis.com` и веб-домены Gemini).
- Их реестр публичных Smart DNS ([`src/russiafancylists/config/providers.json`](https://github.com/Noktomezo/RussiaFancyLists/blob/main/src/russiafancylists/config/providers.json)) используется как дополнительный источник при нажатии **«Обновить DNS из сети»** (или `python3 ag_dns.py sync`). При синхронизации каждый кандидат проверяется на реальную подмену `daily-cloudcode-pa.googleapis.com`: провайдеры, отдающие только обычные Google IP (`comss`, `xbox-dns`, `dns.commonnet.work`), отфильтровываются автоматически.
- Замер 23.11.2026 (direct `en0`, без VPN): `dns.zapret.moe` прошёл DNS + TLS/API напрямую (`185.4.64.180`); `dns.dagami.ru`, `dns.malw.link`, `dns.geohide.ru` (на `37.230.192.51`) и `dns.bezmezhau.com` вернули прокси-адреса или таймаут прокси напрямую; `dns.wlrus.cfd` отклоняется проверкой TLS-сертификата (`curl exit 60`); `dns.dns-ai.ru` и `test-dns.dagami.ru` на момент проверки не отвечали.

## CLI и разработка

Нужны macOS и Python 3.10+. Скопируйте `antigravity_dns.example.txt` в `antigravity_dns.txt`, добавьте свои DoH URL.

```sh
bash ag_unlocker_mac.sh plan --path auto
bash ag_unlocker_mac.sh watch --path auto
bash ag_unlocker_mac.sh recover
python3 ag_dns.py sync
python3 -m unittest discover -s tests -v
```

CLI изменяет только управляемый блок Antigravity в hosts, сохраняет чужие строки, метаданные и резервную копию. Сеансы и отмена защищены блокировками. `--provider` выбирает отдельный URL или имя сервера. После изменения списка перезапустите watch. Не запускайте одновременно GUI и CLI watch.

Для GUI и DMG из исходников нужны только Swift Command Line Tools (`swiftc`):
- dev-сборка: `bash gui/build.sh`
- релизный DMG (`dist/`): `bash gui/release.sh`

Исходники: `gui/App.swift` — интерфейс SwiftUI, `gui/DNSWire.swift` и `gui/Engine.swift` — нативный DNS-движок, диагностика и синхронизация, `gui/HostsHelper.swift` — помощник записи `/etc/hosts`, `ag_dns.py` — CLI DNS-движок, `providers.json` — курируемый список публичных DoH. Личные конфиги, кэш синхронизации, журналы и сборочные файлы исключены из Git.

## Нужен ли бинарный патч?

Кнопка «Диагностика Antigravity» показывает установленную версию и маркеры прежнего патча, не меняя файлы. «Открыть Antigravity» запускает приложение после включения DNS; уже открытое приложение эта кнопка не перезапускает.

Изучен [Asalio123/antigravity-unlocker](https://github.com/Asalio123/antigravity-unlocker): он заменяет строку `ineligible` в Language Server, у старой IDE также меняет JS авторизации и переподписывает bundle. Это отдельный от DNS механизм. Наличие строки в бинарнике не доказывает необходимость или совместимость патча. README автора описывает macOS-проверки Desktop до 2.19.1; для установленной при исследовании версии 2.33.0 подтверждения не найдено. Старая IDE 2.1.1 на проверенном Mac уже имела маркеры патча.

Поэтому автоматическое патчирование и watchdog не добавлены. Серверный `User location is not supported` требует проверки выхода/DNS и нового запроса модели; переименование клиентского поля само по себе не подтверждает устранение отказа. Для расследования `ineligible` при входе нужна конкретная ошибка и проверка соответствующей версии. Исходники стороннего патчера не исполнялись и не включены в приложение.
