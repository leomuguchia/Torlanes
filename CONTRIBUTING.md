# Contributing

Issues and PRs are welcome, from typo fixes to new features. You don't need Tor, root or systemd to work on most of this.

## Getting set up

```bash
git clone https://github.com/<you>/Torlanes.git && cd Torlanes
sudo apt install shellcheck python3        # tools used by make check
make check                                  # lint plus all tests, no root needed
./bin/torlanes help                         # run straight from the checkout
```

Running real pools (`up`, `gateway on`) needs Debian or Ubuntu with systemd and sudo. Use a VM or a spare box if you want to try them.

## Layout

`bin/torlanes` is a thin entrypoint. Everything else lives in `lib/`, one concern per file (see the README). To add a command, give it its own module, add the module name to the list in `bin/torlanes`, and wire it into `lib/cli.sh`.

## Before you open a PR

```bash
make check     # bash -n, shellcheck, python compile, tests/smoke.sh, tests/test_gateway.py
```

- Add or update a test for any new logic. `tests/smoke.sh` covers the shell code with fake data (no Tor needed). `tests/test_gateway.py` runs the gateway against fake Tor backends.
- Keep shellcheck clean at `-S warning`.
- Keep code comments short and only where they help.
- Update the README if behaviour changes, and add a line under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md).
- One topic per PR. Small PRs get reviewed faster.

## Ideas to pick up

- Per-request country through the username (for example `country-de-session-abc`), by running one sub-pool per country
- Support for more distros than Debian and Ubuntu
- Export pool stats for Prometheus
- A `torlanes doctor` command that diagnoses a broken pool
- Better exit counts (include more consensus flags)

Open an issue first for anything big, so we can agree on the shape before you spend time on it.

## Scope

torlanes is infrastructure for running Tor proxies: scaling, health, rotation, country selection, load balancing. Feature requests aimed at evasion or at specific targets (fingerprint spoofing, CAPTCHA bypass, per-site modules) are out of scope.

## Releases (maintainers)

Versions follow [semver](https://semver.org): PATCH for fixes, MINOR for backward-compatible features, MAJOR for breaking changes.

1. Move the `## [Unreleased]` notes in CHANGELOG.md under a new `## [X.Y.Z] - date` heading.
2. Set `VERSION=X.Y.Z` in `lib/config.sh`. The smoke tests fail if the changelog has no entry for it.
3. Merge to `main`, then tag and push:
   ```bash
   git tag vX.Y.Z && git push origin vX.Y.Z
   ```
4. The release workflow checks the tag matches `VERSION`, then publishes the GitHub release. Users get it with `sudo torlanes update`.
