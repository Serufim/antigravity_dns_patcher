# Spec Delta

## Purpose

Defines the Windows DNS/DoH resolution engine, strict TLS and API probing, Windows network snapshot and route verification, provider configuration and online sync, and Antigravity regional-error log monitoring.

## ADDED Requirements

### Requirement: Bounded RFC 1035 DNS wire parsing and public IPv4 filtering
The engine SHALL build standard recursive IPv4 A-record DNS queries and parse DNS wire responses within 12 to 65535 bytes, enforcing matching transaction ID, QR response flag, zero opcode/rcode/truncation errors, question count equal to 1, bounded pointer decompression (maximum 128 steps without cycles), CNAME chain validation (maximum 128 steps without cycles), and filtering out non-public IPv4 addresses across all 15 reserved CIDR ranges.

#### Scenario: Valid CNAME and public IPv4 A-record response
- **WHEN** a DoH response contains a valid DNS wire message with a CNAME chain leading to a public IPv4 A record
- **THEN** the parser returns the sorted list of resolved public IPv4 addresses

#### Scenario: Malformed pointer loop or private IPv4 answer
- **WHEN** a DNS wire response contains a compression pointer loop, mismatched ID, or only private/reserved IPv4 addresses (e.g. `127.0.0.1`, `10.0.0.1`, `192.168.1.1`)
- **THEN** pointer loops fail validation with an error and private/reserved IPv4 addresses are excluded from the returned list

### Requirement: Strict DoH endpoint validation and wire transport
The engine SHALL accept only `https://` DoH URLs without whitespace, control characters, userinfo, query strings, fragments, or non-443 ports, and SHALL send DNS wire queries (`?dns=<base64url-nopad>`, `accept: application/dns-message`) over HTTP/2 without environment proxies, validating the server TLS certificate against the Windows trust store and connecting directly to bootstrap or reference-resolved IPv4 addresses with SNI.

#### Scenario: Rejecting invalid DoH or DoT endpoint
- **WHEN** a user provides a DoT hostname without scheme, an `http://` URL, or a URL with query parameters or non-443 port
- **THEN** validation fails with a Russian error message explaining that a full `https://` DoH URL is required

#### Scenario: Direct bootstrap DoH query without system proxy
- **WHEN** the engine queries a DoH provider for a domain
- **THEN** the request bypasses system/environment proxies, enforces SNI for the provider host, and accepts only HTTP 200 responses with `application/dns-message` content type

### Requirement: Reference resolution and Google IP range filtering
The engine SHALL resolve reference IPs via `dns.google` (`8.8.8.8`, `8.8.4.4`) and `cloudflare-dns.com` (`1.1.1.1`, `1.0.0.1`), load official Google IPv4 CIDRs from `https://www.gstatic.com/ipranges/goog.json`, and exclude any candidate IP that matches reference answers or belongs to Google IP ranges when discovering or probing Antigravity proxies for `daily-cloudcode-pa.googleapis.com` and `generativelanguage.googleapis.com`.

#### Scenario: Filtering out non-proxying DNS provider
- **WHEN** a candidate DoH provider returns only IPv4 addresses present in reference DNS answers or within Google IP ranges
- **THEN** the engine classifies the provider as not supporting Antigravity (`google_only`) and does not include those IPs in a proxy plan

### Requirement: Strict TLS and API transport probing
The engine SHALL probe each candidate IPv4 with SNI, strict TLS certificate validation, and peer IP equality verification. It SHALL check `daily-cloudcode-pa.googleapis.com` via POST `/v1internal:loadCodeAssist` expecting HTTP 401 `UNAUTHENTICATED`, and `generativelanguage.googleapis.com` via GET `/` expecting HTTP 200, 204, or 404. In `stable` mode, it SHALL run 3 probes spaced 500 ms apart and report the maximum latency.

#### Scenario: Candidate passes TLS and anonymous API check
- **WHEN** `daily-cloudcode-pa.googleapis.com` on candidate IP returns HTTP 401 with JSON `error.status == "UNAUTHENTICATED"` and `generativelanguage.googleapis.com` returns HTTP 200, 204, or 404
- **THEN** the probe succeeds and reports latency without claiming account generation eligibility

#### Scenario: Certificate mismatch or unexpected peer IP
- **WHEN** TLS certificate validation fails or the connected peer IP differs from the candidate IP
- **THEN** the probe fails and rejects the candidate

### Requirement: Windows network snapshot and per-IP route verification
The engine SHALL capture the current Windows network state (default route interface, physical non-tunnel interface, local source IP, and `direct` vs `vpn` mode), detect network changes during discovery or watch, and verify that every pinned candidate IPv4 routes through the expected interface for the active mode before applying or keeping a plan.

#### Scenario: Network interface changes mid-watch
- **WHEN** the active default route or physical interface changes while a watch session is running
- **THEN** the engine withdraws active pins, logs the new network snapshot, and re-runs discovery

#### Scenario: Candidate IP routes through mismatched interface
- **WHEN** route lookup for a candidate IP resolves to an interface other than the expected physical or tunnel interface
- **THEN** the plan is marked unhealthy and withdrawn before rediscovery

### Requirement: Provider configuration persistence and online sync
The engine SHALL store custom DoH URLs in `%APPDATA%\AG unlock\antigravity_dns.txt` and synced public DoH providers in `%APPDATA%\AG unlock\synced_dns.json`, ship the 9 built-in providers as fallback, and support online sync from the curated `providers.json` feed and `RussiaFancyLists` filtered by real proxy resolution of `daily-cloudcode-pa.googleapis.com`.

#### Scenario: Online sync filters RussiaFancyLists candidates
- **WHEN** the user triggers online sync
- **THEN** the engine fetches the curated feed and `RussiaFancyLists`, tests each new `RussiaFancyLists` endpoint against `daily-cloudcode-pa.googleapis.com`, persists valid proxy providers to `synced_dns.json`, and reports counts of added and filtered providers

### Requirement: Windows Antigravity regional-error log monitoring
The engine SHALL monitor Antigravity's `language_server.log` on Windows for new lines containing both `User location is not supported for the API use` and `FAILED_PRECONDITION`, handling missing files, log rotation, truncation, and capping reads to at most 1 MiB of tail data per poll.

#### Scenario: Regional error detected after 30-second grace period
- **WHEN** a new log line containing both `User location is not supported for the API use` and `FAILED_PRECONDITION` appears at least 30 seconds after applying a plan
- **THEN** the engine excludes the currently pinned IPs for the remainder of the session, withdraws pins, and discovers an alternative exit
