# Spec Delta

## Purpose

Defines multi-packet large-payload (~64 KB) anonymous transport probing to detect proxies or network paths that drop large POST requests with EOF before pinning them.

## ADDED Requirements

### Requirement: Multi-packet 64 KB anonymous POST probe
During `stable` probing and plan discovery for `daily-cloudcode-pa.googleapis.com`, the engine SHALL follow the initial small `POST /v1internal:loadCodeAssist` check with a second ~64 KB JSON `POST /v1internal:loadCodeAssist` check, expecting HTTP 401 with JSON `error.status == "UNAUTHENTICATED"` and matching peer IP.

#### Scenario: Proxy passes 2-byte probe but drops 64 KB POST with EOF
- **WHEN** a candidate IP returns HTTP 401 `UNAUTHENTICATED` for `{}` but drops or times out on the ~64 KB POST payload
- **THEN** the probe fails, rejects that candidate IP from the plan, and reports `Рвёт крупные запросы`

#### Scenario: Proxy passes both small and 64 KB probes
- **WHEN** a candidate IP returns HTTP 401 `UNAUTHENTICATED` with matching peer IP for both `{}` and the ~64 KB POST payload
- **THEN** the probe succeeds and reports the maximum observed latency
