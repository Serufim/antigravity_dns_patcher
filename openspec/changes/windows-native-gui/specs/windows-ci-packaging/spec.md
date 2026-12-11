# Spec Delta

## Purpose

Defines automated Windows CI testing, single-file `win-x64` binary publishing via GitHub Actions, portable release packaging, and Windows user documentation.

## ADDED Requirements

### Requirement: Automated GitHub Actions build and offline test verification
The repository SHALL include `.github/workflows/windows-build.yml` running on `windows-latest` to restore, build, and execute `dotnet test` for `windows/AGUnlock.sln` on pushes, pull requests affecting Windows files, and version tags.

#### Scenario: Pull request or push triggers Windows build and tests
- **WHEN** changes are pushed to `windows/**` or `.github/workflows/windows-build.yml`
- **THEN** GitHub Actions runs `dotnet restore`, `dotnet build`, and `dotnet test` and fails the workflow if any test fails

### Requirement: Self-contained single-file win-x64 publishing and release packaging
The GitHub Actions workflow SHALL publish `AGUnlock.App` and `AGUnlock.HostsHelper` as self-contained single-file `win-x64` executables, bundle them with `windows/README.md` into a portable `.zip` workflow artifact, and attach the `.zip` to GitHub Releases on version tags.

#### Scenario: Version tag produces portable release zip
- **WHEN** a tag matching `v*` (or `win-v*`) is pushed
- **THEN** the workflow publishes both single-file `win-x64` executables, packages them into a `.zip` archive, and uploads it as a GitHub Release asset

### Requirement: Windows user and developer documentation
The repository SHALL include `windows/README.md` (linked from the root `README.md`) documenting Windows installation, Windows SmartScreen first-run handling, one-time no-UAC service setup and removal, emergency recovery, and GitHub Actions build steps.

#### Scenario: User follows recovery and SmartScreen instructions
- **WHEN** a Windows user consults `windows/README.md`
- **THEN** it clearly explains how to bypass SmartScreen for an unsigned `.exe`, how to enable/disable the no-UAC service, and how to recover hosts if the app exited abnormally
