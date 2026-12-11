# Tasks

## 1. Solution Structure & Core Engine (`AGUnlock.Core`)

- [x] 1.1 Create `windows/AGUnlock.sln` with `AGUnlock.Core` (`net8.0`), `AGUnlock.HostsHelper` (`net8.0-windows`), `AGUnlock.App` (`net8.0-windows` WPF), and `AGUnlock.Tests` (`net8.0` xUnit), and verify `dotnet build` / project references resolve cleanly.
- [x] 1.2 Implement RFC 1035 DNS wire builder/parser, DoH endpoint validation, IPv4 CIDR/public IPv4 filtering (all 15 reserved ranges), and unit tests in `AGUnlock.Tests` verifying pointer-loop rejection, CNAME limits, and private IP exclusion.
- [x] 1.3 Implement `SocketsHttpHandler`-based DoH client and TLS/API prober (direct IPv4 connect with SNI, peer IP verification, strict trust store, no proxy, HTTP/2, `loadCodeAssist` 401 `UNAUTHENTICATED` check, `stable` 3-attempt mode), plus mocked `HttpMessageHandler` tests in `AGUnlock.Tests`.
- [x] 1.4 Implement reference resolution (`dns.google`, `cloudflare-dns.com`), `HostResolveCache`, Google IP ranges loader (`goog.json`), `discoverPlan`, `isPlanHealthy`, and `probeProvider`, with unit tests verifying Google-range filtering and plan selection.
- [x] 1.5 Implement Windows network snapshot (`NetworkSnapshot`) and per-IP route verification (`GetBestInterfaceEx` P/Invoke with testable abstraction), plus unit tests for `direct` vs `vpn` mode and route-mismatch detection.
- [x] 1.6 Implement `ProviderStore` (`%APPDATA%\AG unlock\antigravity_dns.txt`, `synced_dns.json`), 9 built-in providers, and `syncOnline` (`providers.json` + `RussiaFancyLists` filtering), with offline unit tests using temporary directories and mocked feeds.
- [x] 1.7 Implement Windows `RegionLogMonitor` (auto-discovery of `language_server.log`, 1 MiB tail cap, rotation/truncation handling) and read-only Windows Antigravity binary diagnostics (`ineligible`/`inexigible` marker scan), with unit tests on synthetic log and binary fixtures.

## 2. Privileged Hosts Manager & Windows Service (`AGUnlock.HostsHelper`)

- [x] 2.1 Implement `HostsManager` transaction engine (`# AG_UNLOCKER_HOSTS_BEGIN/END`, 3 allowed domains, public IPv4 validation, reparse-point rejection, `.ag-v3.lock`, `.ag-v3.backup`, `.ag-v3.session` UUID ownership, atomic replace with AV-lock retry, Windows DNS cache flush) and xUnit tests on temp hosts files covering `begin`, `apply`, `clear`, `finish`, `recover`, exit code 2, and malformed block rejection.
- [x] 2.2 Implement CLI command dispatch (`--version`, `begin`, `apply`, `clear`, `finish`, `recover`, `--hosts`, `--result-file`) and Named Pipe JSON IPC protocol (`\\.\pipe\AGUnlockHostsV1`), with IPC round-trip tests in `AGUnlock.Tests`.
- [x] 2.3 Implement Windows Service host (`AGUnlockHostsService`) and `install-service` / `uninstall-service` commands (copy to `%ProgramFiles%\AG unlock\AGUnlock.HostsHelper.exe`, Service Control Manager registration, strict Named Pipe DACL for SYSTEM + Administrators + installing user SID).

## 3. Native WPF GUI (`AGUnlock.App`)

- [x] 3.1 Implement `HostsClient` in `AGUnlock.App` supporting Named Pipe calls when `AGUnlockHostsService` is ready and UAC `runas` with secure `--result-file` fallback otherwise, plus service status detection (`active` / `update needed` / `off`).
- [x] 3.2 Implement `MainViewModel` with single-instance watch lock (`%APPDATA%\AG unlock\ag-v3.watch`), 1.5s hosts polling, watch loop (30s grace before region-log switch, 600s rediscovery, 15s→120s backoff, withdraw unhealthy pins before rediscovery), and clean shutdown on window close.
- [x] 3.3 Build WPF `MainWindow.xaml` & diagnostics modal matching macOS `AG unlock` 2.0.0 layout in Russian (header status, no-UAC service banner, action bar, provider selector, custom DoH input, provider list with per-row check/delete, auto-scrolling 24k-char monospaced log).

## 4. CI, Packaging & Documentation

- [x] 4.1 Create `.github/workflows/windows-build.yml` on `windows-latest` to restore, build, run `dotnet test`, publish self-contained single-file `win-x64` executables (`AGUnlock.App.exe`, `AGUnlock.HostsHelper.exe`), package the portable `.zip` artifact, and upload release assets on version tags.
- [x] 4.2 Write `windows/README.md` (installation, Windows SmartScreen instructions, one-time no-UAC service setup/removal, recovery, and CI build) and add a link from root `README.md`.
- [ ] 4.3 Push `feat/windows-gui` (or trigger CI) and verify the `windows-latest` GitHub Actions workflow passes all build, `dotnet test`, and single-file publish steps.
