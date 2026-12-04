# torlanes

**A scalable pool of isolated Tor SOCKS proxies for parallel workloads.**

One script that spins up N separate Tor instances on your machine, each exposed as its own local SOCKS5 proxy (`127.0.0.1:9050`, `9051`, `9052`, ...). Give every worker its own proxy, with its own circuit, instead of sharing one. Scale from 5 to 100+ by changing a number.

Maintained by [@leomuguchia](https://github.com/leomuguchia). Contributions welcome.

## Why

A single Tor SOCKS port means every worker shares circuits and one bottleneck. With one proxy per worker:

- each worker gets its own circuit (and usually its own exit IP)
- one slow or broken circuit doesn't drag everything else down
- each proxy can request a fresh circuit independently
- scaling up or down is one command

## Requirements

- Debian or Ubuntu with systemd
- root access (`sudo`) for `up`, `down` and `rotate`
- Tor from the distro packages (the script installs `tor` and `curl` if they're missing)

## Install

```bash
git clone https://github.com/leomuguchia/Torlanes.git
cd Torlanes
sudo ./install.sh            # or: sudo make install
```

This puts `torlanes` in `/usr/local/bin` and its modules in `/usr/local/lib/torlanes`. To remove it: `sudo ./install.sh uninstall`.

You can also run it straight from the repo without installing: `sudo ./bin/torlanes up 20`.

## Quickstart

```bash
sudo torlanes up 20      # create and start 20 proxies
sudo torlanes status     # see what's healthy
sudo torlanes test       # check exit IPs
```

## Commands

| Command | What it does |
|---|---|
| `up <N>` | Make the pool exactly N proxies. Safe to re-run; scales up and down. |
| `down` | Stop and remove every instance. |
| `status [-v]` | Health heatmap. `-v` gives a per-instance table. |
| `rotate [port\|all]` | Ask for a fresh circuit (NEWNYM). |
| `test` | Probe each proxy and report how many distinct exit IPs you got. |

## Using the proxies

Proxy `i` listens on port `9050 + i`. Use `socks5h` (not `socks5`) so DNS also goes through Tor.

```bash
curl --socks5-hostname 127.0.0.1:9055 https://check.torproject.org/api/ip
```

```python
# pip install requests[socks]
import requests
p = f"socks5h://127.0.0.1:{9050 + worker_id}"
requests.get("https://check.torproject.org/api/ip", proxies={"http": p, "https": p})
```

```js
// npm i socks-proxy-agent
import { SocksProxyAgent } from "socks-proxy-agent";
const agent = new SocksProxyAgent(`socks5h://127.0.0.1:${9050 + workerId}`);
```

The proxies listen on `127.0.0.1` only. To reach them from another machine, use an SSH tunnel or a private network (WireGuard, Tailscale). Don't bind them to `0.0.0.0` without protection, or you'll have an open proxy.

## What this is (and isn't)

torlanes manages the pool; Tor does the proxying. That means:

- Exit IPs are public Tor exit nodes. Some sites block or challenge them.
- It's slower than a normal proxy because traffic crosses three relays.
- Each instance picks its own exit, so duplicates happen and `rotate` can land on the same exit again.
- It's not a residential-proxy replacement. It's for privacy, isolation and parallelism.
- There's no single rotating endpoint: each worker uses its own port.

## Already running Tor?

The script turns off the default `tor.service` / `tor@default.service` because they use port 9050, which proxy 0 needs. Your configs in `/etc/tor/torrc` aren't deleted. If you depend on the default service, don't run this on that machine, or change `START_PORT`.

## Config

Set as environment variables (use `sudo -E` to keep them):

| Variable | Default | Meaning |
|---|---|---|
| `START_PORT` | `9050` | First SOCKS port |
| `CTRL_BASE` | `9150` | First control port |
| `BATCH` | `10` | Instances started per batch |
| `BATCH_SLEEP` | `5` | Seconds between batches |
| `BOOT_TIMEOUT` | `300` | Max seconds to wait for bootstrap |
| `NO_COLOR` | unset | Set to 1 for plain output |

Past 100 proxies, raise `CTRL_BASE` so control ports don't overlap SOCKS ports, e.g. `CTRL_BASE=9500 sudo -E torlanes up 150`.

## Limits

Your RAM is the real limit: budget roughly 50-100 MB per instance (about 60-80 on an 8 GB machine). Tor rate-limits circuit rotation to about once per 10 seconds per instance, and `rotate` needs root because it reads each instance's auth cookie.

## Project layout

```
torlanes/
├── bin/torlanes      entrypoint: finds lib/, loads the modules, runs main
├── lib/
│   ├── config.sh     defaults and env overrides
│   ├── ui.sh         colors, progress bars, message helpers
│   ├── instance.sh   create/destroy one Tor instance, wait for bootstrap
│   ├── pool.sh       up / down (scaling)
│   ├── status.sh     heatmap, table, --watch, --short
│   ├── rotate.sh     fresh circuits (NEWNYM)
│   ├── probe.sh      exit-IP test
│   ├── lb.sh         optional HAProxy load-balanced endpoint
│   └── cli.sh        help text and command dispatch
├── tests/smoke.sh    no-root tests (syntax, rendering, config generation)
├── install.sh        install / uninstall (also behind `make install`)
├── Makefile          check, lint, test, install
├── CONTRIBUTING.md
└── LICENSE
```

## Contributing

Issues and PRs are welcome. Run `make check` before opening a PR. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE).