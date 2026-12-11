# Spec Delta

## Purpose

Defines the narrow privileged Windows hosts helper and optional Windows Service for atomic, lock-coordinated management of Antigravity DNS pins in the Windows hosts file.

## ADDED Requirements

### Requirement: Scoped hosts block management and validation
The hosts helper SHALL modify only `%SystemRoot%\System32\drivers\etc\hosts` (or an explicit `--hosts <path>` target for isolated tests) and only within the `# AG_UNLOCKER_HOSTS_BEGIN` and `# AG_UNLOCKER_HOSTS_END` block, allowing only `daily-cloudcode-pa.googleapis.com`, `generativelanguage.googleapis.com`, and `cloudcode-pa.googleapis.com` mapped to public IPv4 addresses.

#### Scenario: Rejecting disallowed domain or private IPv4
- **WHEN** an `apply` command includes an unlisted domain or a private/reserved IPv4 address
- **THEN** the helper rejects the command with a non-zero exit code and leaves the hosts file unchanged

### Requirement: Preservation of unrelated hosts content, metadata, and safety checks
The hosts helper SHALL preserve all unrelated lines, existing line endings, and file permissions/ACLs, reject symlinks or NTFS reparse points for the hosts, lock, session, and backup files, and reject duplicate, unclosed, or malformed managed blocks.

#### Scenario: Preserving unrelated entries during apply and clear
- **WHEN** `apply` adds Antigravity pins and `finish` later removes them
- **THEN** all unrelated entries, comments, and original line endings remain intact and a pre-mutation backup is saved to `<hosts>.ag-v3.backup`

#### Scenario: Rejecting reparse point or malformed managed block
- **WHEN** the target hosts file is a symlink/reparse point or contains duplicate `# AG_UNLOCKER_HOSTS_BEGIN` markers
- **THEN** the helper refuses to mutate the file and returns an error

### Requirement: Atomic replacement, locking, session ownership, and DNS cache flush
The hosts helper SHALL serialize mutations using `<hosts>.ag-v3.lock`, enforce UUID session ownership via `<hosts>.ag-v3.session` for `begin`, `apply`, `clear`, `finish`, and `recover` (returning exit code 2 if cancelled by `recover`), perform atomic replacement, and flush the Windows DNS resolver cache when mutating the system hosts file.

#### Scenario: Recover cancels an active session
- **WHEN** `recover` is invoked while a watch session holds a session token
- **THEN** the helper clears the session token, removes the managed block, flushes the Windows DNS cache, and subsequent `apply` or `clear` calls with the old token fail with exit code 2

### Requirement: Narrow CLI interface and dual elevation model
The hosts helper SHALL expose `--version`, `begin`, `apply`, `clear`, `finish`, `recover`, `install-service`, and `uninstall-service` commands, supporting on-demand UAC elevation (`runas`) as the default mode and an optional Windows Service (`AGUnlockHostsService`) installed to `%ProgramFiles%\AG unlock\AGUnlock.HostsHelper.exe`.

#### Scenario: On-demand UAC execution captures output
- **WHEN** the GUI runs without the service installed and invokes a hosts mutation
- **THEN** it launches `AGUnlock.HostsHelper.exe` with UAC elevation and reads the command exit status and stdout/stderr from a secure temporary result file

#### Scenario: Installing and using the no-UAC Windows Service
- **WHEN** the user triggers one-time no-UAC setup (`install-service`)
- **THEN** the helper copies itself to `%ProgramFiles%\AG unlock\AGUnlock.HostsHelper.exe`, registers `AGUnlockHostsService`, and listens on Named Pipe `\\.\pipe\AGUnlockHostsV1` with a DACL restricted to SYSTEM, Administrators, and the installing user SID

#### Scenario: Removing the no-UAC Windows Service
- **WHEN** the user triggers `uninstall-service`
- **THEN** the service is stopped and deleted and the installed binary in `%ProgramFiles%\AG unlock\` is removed
