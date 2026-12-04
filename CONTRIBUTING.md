# Contributing

Issues and PRs are welcome.

## Layout

`bin/torlanes` is a thin entrypoint. Everything else lives in `lib/`, one concern per file
(see the table in the README). Add new commands as their own module and wire them into
`lib/cli.sh` and the module list in `bin/torlanes`.

## Before you open a PR

```bash
make check     # bash -n, shellcheck (if installed) and tests/smoke.sh
```

The smoke tests need no root, Tor or systemd. If you add pure logic (rendering, config
generation), add a test for it in `tests/smoke.sh`.

## Scope

torlanes is infrastructure for running Tor proxies: scaling, health, rotation, load
balancing. Feature requests aimed at evasion or at specific targets (fingerprint spoofing,
CAPTCHA bypass, per-site modules) are out of scope.
