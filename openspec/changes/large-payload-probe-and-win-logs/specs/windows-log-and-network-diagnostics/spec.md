# Spec Delta

## Purpose

Defines full Windows Antigravity log discovery across Desktop, IDE, and CLI, fast 5-second proxy-drop switching, and extended Windows network diagnostics.

## ADDED Requirements

### Requirement: Complete Windows Antigravity log discovery
On Windows, the log monitor SHALL scan up to 8 `Antigravity*` directories under `%APPDATA%` and `%LOCALAPPDATA%` for `language_server*.log` and `ls-main.log`, as well as `%USERPROFILE%\.gemini\antigravity-cli\log\cli-*.log`, selecting the most recently modified log file and logging its path when a watch session starts.

#### Scenario: IDE ls-main.log is selected when language_server.log is absent
- **WHEN** Antigravity IDE writes logs to `%APPDATA%\Antigravity\logs\20261211\ls-main.log`
- **THEN** the Windows log monitor discovers `ls-main.log`, tracks new lines appended to it, and records its path in the session log

### Requirement: Fast 5-second grace period for proxy stream drops
Both Windows and macOS watch loops SHALL react to `ProxyDropped` log events (`EOF` / `use of closed network connection`) after a 5-second grace period from applying a plan, while keeping the 30-second grace period for `RegionBlocked` events.

#### Scenario: Proxy drops streamGenerateContent 10 seconds after plan apply
- **WHEN** a `streamGenerateContent` EOF line appears 10 seconds after applying a plan
- **THEN** the watch loop immediately excludes the pinned IPs, clears hosts, and searches for another exit without waiting 30 seconds

### Requirement: Extended Windows network and proxy diagnostics
The Windows `Диагностика Antigravity` report SHALL include the active discovered log file path, any configured `HTTP_PROXY` / `HTTPS_PROXY` environment variables, and the active network adapter's IPv4 MTU and IPv6 presence.

#### Scenario: Diagnostics highlights proxy env vars and adapter MTU
- **WHEN** the user runs `Диагностика Antigravity` on Windows with `HTTPS_PROXY` set
- **THEN** the diagnostics report displays the detected proxy variable, adapter MTU, IPv6 status, and active log path
