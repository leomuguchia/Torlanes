# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com),
and versions follow [Semantic Versioning](https://semver.org): MAJOR for breaking changes,
MINOR for new features, PATCH for fixes.

## [Unreleased]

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
