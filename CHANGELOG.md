# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com),
and versions follow [Semantic Versioning](https://semver.org): MAJOR for breaking changes,
MINOR for new features, PATCH for fixes.

## [Unreleased]

### Added
- `doctor [--live]`: one read-only command that checks the machine (OS, systemd, tor, curl, python3, geoip, competing default tor service, free ports, RAM), the pool, and the gateway. Warnings never make it fail. `--live` sends real requests.
- `docs/USAGE.md`: the rotation model, keep-alive gotcha, retry guidance, concurrency sizing, and Python (requests, httpx), Node and curl examples. Code samples in the docs are syntax-checked by the tests.
- README: retry-with-a-fresh-identity example and a Known limitations section.

### Changed
- `gateway on` waits for the port to listen before saying it is live, and warns if it does not come up in a few seconds.
- `test` now shows distinct /24s as a bar against distinct IPs (the busiest /24 line stays).

## [1.1.1] - 2026-12-06

### Added
- Spread mode (`gateway spread on|off|status|usable`): requests running at the same time never share an exit IP or /24. SOCKS password `neighbors` allows a shared /24, never a shared IP. Off by default.
- `test` and `gateway test` report distinct /24s and the busiest one.

### Deprecated
- `lb` is now legacy and will be removed in 2.0. It still works, but prints a notice. Use `gateway`, which rotates per connection.

### Changed
- `lb on` refuses a port the gateway is already using, with a hint to pick another. (`gateway on` already did the same the other way round.)

## [1.1.0] - 2026-12-05

### Added
- `gateway`: one rotating SOCKS5 endpoint. No username gives a fresh circuit on every connection; a username gives a sticky session (same username, same IP). Standard-library Python, run as an unprivileged systemd service.
- Exit country filter: `up <N> -c us`, and `country [CC|off]` to change it on a running pool. Warns when a country has no or few exit relays.
- `test` reports how many exit IPs fall in the filter, plus a country breakdown (checked against Tor's own geoip database).
- `test unique [N]`: parallel requests with a shared identity vs a unique SOCKS username each.
- `test rotate`: exit IP before and after NEWNYM.
- `update [--check] [-y]`: check GitHub for a newer release and install it.
- Semantic versioning, this changelog, and a tag-driven release workflow.

### Changed
- `lb test` now uses a unique SOCKS username per request, so it measures real rotation.
- `rotate` no longer claims that Tor rate-limits show up as failures; Tor accepts NEWNYM and delays it.
- README rewritten: what torlanes is, what kind of IPs it gives you, and how it compares to paid proxy networks.

### Notes
- `lb` still works but has no rotation. Use `gateway` when you want rotating IPs.

## [1.0.0]

### Added
- Pool of isolated Tor SOCKS5 instances: `up`, `down`, `status` (heatmap, `-v`, `-w`, `-s`), `rotate`, `test`.
- `lb`: optional HAProxy load-balanced endpoint.
- Modular layout (`bin/` and `lib/`), `install.sh`, Makefile, smoke tests and CI.
