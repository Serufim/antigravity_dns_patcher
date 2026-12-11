# AG unlock для Windows

Лёгкое нативное WPF-приложение для Windows 10/11 (x64): временные DNS-пины для Antigravity, список своих DoH, проверка каждого источника и автоматическое переключение при сбоях.

## Установка

1. Скачайте `AG-unlock-windows-x64.zip` из [Releases](https://github.com/Serufim/antigravity_dns_patcher/releases) (или из артефактов GitHub Actions **Windows Build & Test**).
2. Распакуйте архив в любую папку (например, `C:\Tools\AG unlock\`). Внутри должны лежать рядом:
   - `AGUnlock.App.exe`
   - `AGUnlock.HostsHelper.exe`
3. Запустите `AGUnlock.App.exe`.

> **Windows SmartScreen:** исполняемые файлы не имеют коммерческой подписи Authenticode. При первом запуске Windows Defender SmartScreen может показать предупреждение — нажмите **«Подробнее» → «Выполнить в любом случае»**, если доверяете скачанному релизу (хеши можно сверить по `SHA256SUMS.txt`).

## Использование

1. При необходимости добавьте свой **DoH URL** (`https://сервер/путь/ключ`). DoT-имена не поддерживаются.
2. Нажмите **«Проверить»** напротив источника или **«Проверить все»** — проверяются DNS, TLS, API и маршрут без записи в `hosts`.
3. Нажмите **«Обновить DNS из сети»**, чтобы подтянуть свежий список публичных DoH (`providers.json` и отфильтрованных кандидатов из `RussiaFancyLists`), не затрагивая ваши личные URL.
4. Выберите источник или «Автоматически — все DNS» и нажмите **«Включить»** (подтвердите запрос UAC, если не включён режим без UAC).
5. Дождитесь применения плана, перезапустите Antigravity и отправьте запрос модели.
6. **«Выключить / восстановить DNS»** (или обычное закрытие окна) останавливает наблюдение и снимает управляемые пины из `hosts`.
7. Приложение автоматически проверяет новые релизы на GitHub (и по кнопке **«Проверить обновления»**). При выходе новой версии появится баннер **«Обновить сейчас»**: обновление проверяется по `SHA256SUMS.txt`, аккуратно снимает пины и перезапускает приложение.

Личные DoH URL хранятся в `%APPDATA%\AG unlock\antigravity_dns.txt`, синхронизированный список — в `%APPDATA%\AG unlock\synced_dns.json`.

## Режим без повторного UAC (опционально)

По умолчанию каждое изменение `%SystemRoot%\System32\drivers\etc\hosts` запрашивает подтверждение UAC.

- Нажмите **«Настроить без UAC (1 раз)»** (или выполните скопированную команду от администратора).
- `AGUnlock.HostsHelper.exe` копируется в `%ProgramFiles%\AG unlock\AGUnlock.HostsHelper.exe` и регистрируется как служба `AGUnlockHostsService`.
- Служба принимает только команды управления блоком `# AG_UNLOCKER_HOSTS_BEGIN/END` через Named Pipe `\\.\pipe\AGUnlockHostsV1` с ACL, ограниченным `SYSTEM`, `Administrators` и SID текущего пользователя.
- Кнопка **«Отключить режим без UAC»** в любой момент останавливает и удаляет службу и её копию из `%ProgramFiles%\AG unlock\`.

## Аварийное восстановление

Если приложение завершилось аварийно (например, через Диспетчер задач) и пины остались в `hosts`:

- Откройте `AGUnlock.App.exe` и нажмите **«Выключить / восстановить DNS»**, либо
- Запустите от администратора:

```powershell
.\AGUnlock.HostsHelper.exe recover
```

## Сборка и тесты (для разработчиков)

На Windows (или в GitHub Actions на `windows-latest`, .NET 8 SDK):

```powershell
dotnet restore windows/AGUnlock.sln
dotnet build windows/AGUnlock.sln -c Release
dotnet test windows/AGUnlock.sln -c Release
```
