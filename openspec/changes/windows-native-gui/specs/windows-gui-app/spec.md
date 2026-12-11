# Spec Delta

## Purpose

Defines the native Windows WPF GUI application for AG unlock with full feature parity to the macOS 2.0.0 SwiftUI application.

## ADDED Requirements

### Requirement: Native WPF main window and Russian status controls
The application SHALL provide a native Windows WPF window titled `AG unlock` (minimum size 880x700) in Russian displaying current pin status, `Включить` and `Выключить / восстановить DNS` actions, and polling the system hosts file every 1.5 seconds.

#### Scenario: Idle and active pin status display
- **WHEN** the application starts with no managed pins in hosts and then applies a DNS plan
- **THEN** the header transitions from `Пины выключены` to `Пины включены: <ips>` and updates button enabled states accordingly

### Requirement: No-UAC service status banner and one-time setup
The application SHALL display a status bar for the optional `AGUnlockHostsService` (active, update needed, or off) and provide `Настроить без UAC (1 раз)`, `Отключить режим без UAC`, and `Скопировать команду` controls.

#### Scenario: Service version mismatch prompts update
- **WHEN** `AGUnlockHostsService` is installed but reports a version different from the bundled helper version
- **THEN** the banner indicates an update is required and offers `Обновить (1 раз)` and `Удалить` actions

### Requirement: Antigravity launch and read-only binary diagnostics
The application SHALL provide `Открыть Antigravity` to launch the Windows Antigravity executable and `Диагностика Antigravity` to perform read-only version detection and `ineligible`/`inexigible` marker scanning on Windows Antigravity binaries without modifying files or signatures.

#### Scenario: Read-only diagnostics when Antigravity is installed or absent
- **WHEN** the user clicks `Диагностика Antigravity`
- **THEN** the application displays the detected version and marker state (or a clear message if not found) in a modal dialog without mutating any Antigravity files

### Requirement: Provider management, probing, and online sync UI
The application SHALL allow selecting a specific DoH provider or `Автоматически — все DNS`, adding/removing custom `https://` DoH URLs, probing individual providers (`Проверить`) or all providers concurrently (`Проверить все`), and syncing public feeds (`Обновить DNS из сети`) with a summary banner.

#### Scenario: Probing all providers concurrently without mutating hosts
- **WHEN** the user clicks `Проверить все`
- **THEN** each provider row displays its check progress and final latency or failure reason without writing to the hosts file

### Requirement: Watch session lifecycle, single-instance lock, and clean exit
The application SHALL enforce a single active watch session via `%APPDATA%\AG unlock\ag-v3.watch`, run the discovery and health-check loop (30-second grace period before regional-log switching, 600-second rediscovery interval, 15-to-120-second exponential backoff, withdrawing unhealthy pins before rediscovery), log timestamped events (capped at 24,000 characters), and cleanly stop and remove pins when `Выключить / восстановить DNS` is clicked or the window closes.

#### Scenario: Window close while watch session is active
- **WHEN** the user closes the main window while a watch session is active
- **THEN** the application cancels the watch loop, runs `finish` (and `recover` if pins remain), and only then completes window termination
