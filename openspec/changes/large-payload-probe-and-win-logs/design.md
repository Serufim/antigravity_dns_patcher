# Design

## Context

Пользователь подтвердил: при одинаковом личном DoH на Mac и Windows короткие новые диалоги в Antigravity на Windows работают, а старые диалоги (с разросшимся контекстом) обрываются ошибкой:
`Post "https://daily-cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse": EOF`.

Текущая проба в `AGUnlock.Core` (`DnsEngine.ProbeEndpointAsync`) и `gui/Engine.swift` (`probeEndpoint`) отправляет только 2 байта `"{}"` на `POST /v1internal:loadCodeAssist`. Такой запрос умещается в один TCP-пакет и не выявляет:
1. Прокси-выходы или DPI/Zapret, которые рвут многопакетные HTTP/2 `POST`-запросы (проблемы с Path MTU Discovery, TLS/HTTP2 windowing, буферами прокси).
2. Проблемы на Windows с поиском логов Antigravity IDE (`ls-main.log`) и CLI (`cli-*.log`), из-за чего `RegionLogMonitor` не видел `EOF` и не переключал выход.

## Goals / Non-Goals

**Goals:**
- Выявлять обрыв крупных `POST`-запросов ещё на этапе проверки и выбора DNS-плана (`stable = true`).
- Обеспечить 100% обнаружение логов Antigravity (Desktop, IDE, CLI) на Windows и быструю (5 сек) реакцию на `ProxyDropped`.
- Показать пользователю в «Диагностике Antigravity» сетевые факторы Windows (MTU, IPv6, `HTTP_PROXY`/`HTTPS_PROXY`, путь к логу).

**Non-Goals:**
- Локальный прокси-сервер на `127.0.0.1` или патчинг бинарников/JS Antigravity.
- Автоматическое изменение системного MTU или отключение IPv6 в реестре Windows (диагностика только сообщает об этом).

## Decisions

### 1. Проба крупным телом (~64 КБ) поверх существующего анонимного `loadCodeAssist`
- **Решение**: Добавить опциональный параметр `byte[]? postBody` (или `int payloadBytes`) в `IDirectHttpClient.SendAsync` и `curlRequest`. Когда `stable == true` и домен содержит `cloudcode-pa.`, после стандартных проверок `{}` выполнить одну дополнительную проверку тем же `POST /v1internal:loadCodeAssist`, передав валидный JSON размером ~64 КБ (`{"padding":"aaaa..."}`).
- **Почему ~64 КБ и именно `loadCodeAssist`**:
  - 64 КБ превышает стандартный Ethernet MTU (1500 байт) более чем в 40 раз — этого достаточно, чтобы задействовать сегментацию TCP, HTTP/2 `DATA` фреймы, `WINDOW_UPDATE` и буферы прокси/DPI.
  - Запрос остаётся полностью анонимным (без OAuth-токенов и без расхода квоты) и при исправном транспорте так же возвращает `401 UNAUTHENTICATED`.
  - Если проба `{}` прошла, а 64 КБ-проба упала (EOF / reset / таймаут), возвращаем понятную причину: `Рвёт крупные запросы (64 КБ POST: ...)`.
- **Альтернативы**: Сразу слать 1 МБ (слишком долго на медленных каналах при проверке всех провайдеров). 64 КБ оптимальны по времени и чувствительности.

### 2. Полный поиск логов Antigravity на Windows
- **Решение**: В `RegionLogMonitor.DiscoverWindowsLogPath()`:
  - Перебирать до 8 директорий `Antigravity*` в `%APPDATA%` и `%LOCALAPPDATA%`, внутри `logs` искать `language_server*.log` и `ls-main.log`.
  - Дополнительно проверять `%USERPROFILE%\.gemini\antigravity-cli\log\cli-*.log`.
  - Выбирать самый свежий файл по `LastWriteTimeUtc`.
  - При старте watch-сеанса в `MainViewModel` логировать путь найденного файла (или сообщение, что лог ещё не создан).

### 3. Раздельный grace period: 5 сек для `ProxyDropped`, 30 сек для `RegionBlocked`
- **Решение**:
  - `RegionBlocked` (400/403) остаётся с 30-секундным окном после применения плана, чтобы старый запрос до перезапуска не вызвал ложное переключение.
  - `ProxyDropped` (`EOF` / `closed network connection`) срабатывает уже через 5 секунд после применения плана, так как обрыв сокета проявляется сразу при первом запросе.

### 4. Расширенная диагностика сети Windows
- **Решение**: В `AntigravityDiagnostics.InspectInstallation()` (и/или вспомогательном методе для Windows) добавить блок «Сетевая диагностика Windows»:
  - Активный лог Antigravity (`RegionLogMonitor.DiscoverWindowsLogPath()`).
  - Переменные окружения `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`.
  - Активный адаптер (`NetworkInterface`): IPv4 MTU (`GetIPv4Properties().Mtu`) и наличие глобальных IPv6-адресов.

## Risks / Trade-offs

- **[Увеличение времени `discoverPlan` на ~50–150 мс на провайдера]** → Крупная 64 КБ проба выполняется только 1 раз на кандидата после успешного прохождения базовой пробы `{}` и только при `stable = true`.
- **[Все доступные прокси на Windows рвут 64 КБ]** → `discoverPlan` честно завершится с ошибкой, а в логе пользователь увидит, что проблема именно в обрыве крупных запросов (MTU/DPI/Zapret/прокси), а не в DNS.
