# Tasks

## 1. Large-Payload (~64 KB) Transport Probe (Windows + macOS)

- [x] 1.1 Extend `IDirectHttpClient` / `DirectHttpClient` (`windows/src/AGUnlock.Core/DirectHttpClient.cs`) to accept custom `byte[]? postBody` for `POST` requests, and update `DnsEngine.ProbeEndpointAsync` to run a ~64 KB JSON `POST /v1internal:loadCodeAssist` check when `stable == true` on `cloudcode-pa` domains, reporting `Рвёт крупные запросы` on EOF/network failure.
- [x] 1.2 Add unit tests in `windows/tests/AGUnlock.Tests/ProbeAndDohTests.cs` verifying that a proxy passing `{}` but failing on the ~64 KB payload is rejected with `Рвёт крупные запросы`, while one passing both succeeds.
- [x] 1.3 Add matching ~64 KB `POST` probe in `gui/Engine.swift` (`curlRequest` + `probeEndpoint` when `stable == true`) and verify `bash gui/build.sh` compiles cleanly.

## 2. Complete Windows Log Discovery & Fast Proxy-Drop Reaction

- [x] 2.1 Update `RegionLogMonitor.DiscoverWindowsLogPath()` (`windows/src/AGUnlock.Core/RegionLogMonitor.cs`) to scan up to 8 `Antigravity*` directories under `%APPDATA%` and `%LOCALAPPDATA%` for `language_server*.log` and `ls-main.log`, plus `%USERPROFILE%\.gemini\antigravity-cli\log\cli-*.log`, and log the discovered log path in `MainViewModel.cs`.
- [x] 2.2 Reduce the grace period for `ProxyDropped` events from 30 seconds to 5 seconds (keeping 30 seconds for `RegionBlocked`) in both `windows/src/AGUnlock.App/MainViewModel.cs` and `gui/App.swift`.
- [x] 2.3 Add unit tests in `windows/tests/AGUnlock.Tests/RegionLogAndDiagnosticsTests.cs` covering `ls-main.log` and `cli-*.log` discovery priority by modification time.

## 3. Extended Windows Network Diagnostics & Release `v2.1.2`

- [x] 3.1 Extend `AntigravityDiagnostics.InspectInstallation` (`windows/src/AGUnlock.Core/AntigravityDiagnostics.cs`) to report active Antigravity log path, proxy environment variables (`HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY`), and active adapter MTU & IPv6 status on Windows, with unit test coverage for formatting/env detection.
- [x] 3.2 Bump `VERSION` and `AGUnlock.App.csproj` to `2.1.2`, update `windows/README.md` if needed, run `python3 -m unittest discover -s tests -v`, merge/push, tag `v2.1.2`, and verify GitHub Actions (`build-windows`, `build-macos`, `release`) succeeds.
