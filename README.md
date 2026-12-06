# torlanes

**A free, self-hosted rotating proxy gateway built on Tor.**

Paid proxy networks sell you one address that hands out a different IP on every request, with country targeting and sticky sessions. torlanes gives you the same shape on your own machine, for free, with Tor as the network behind it.

```bash
# paid provider
curl -x http://user-session-abc:pass@gateway.provider.com:8000 https://api.ipify.org

# torlanes
curl -x socks5h://abc:x@127.0.0.1:9000 https://api.ipify.org
```

No username means a fresh IP on every connection. A username means a sticky session: same username, same IP.

Maintained by [@leomuguchia](https://github.com/leomuguchia). Contributions welcome.

## What kind of IPs do you get?

Be clear-eyed about this, because it decides whether torlanes fits your job.

**You get Tor exit IPs. They are not residential.**

- Exit relays are run by volunteers, and most sit in datacenters and hosting providers. A few run on home or business lines.
- The full exit list is public, so IP-reputation services label these addresses as Tor, not just "datacenter". Many sites block or challenge them.
- Treat them as datacenter-grade IPs with an extra Tor flag, not as home users.

| | torlanes | Paid residential | Paid datacenter | Free proxy lists |
|---|---|---|---|---|
| Cost | Free (your CPU and RAM) | Paid, usually per GB | Paid, per IP or per GB | Free |
| IP type | Tor exit relays | Real home and mobile connections | Hosting providers | Mixed, often misconfigured or hijacked servers |
| Looks like | Tor traffic | Ordinary users | Servers | Unknown |
| Blocked by strict sites | Often | Rarely | Sometimes | Often |
| Rotating endpoint | Yes (`gateway`) | Yes | Yes | No |
| Sticky sessions | Yes (username) | Yes | Yes | No |
| Country targeting | Yes (`-c us`), pool-wide | Yes, per request | Yes | Rarely |
| Speed | Slow (three relays) | Medium | Fast | Unreliable |
| Who sees your traffic | The exit relay (use HTTPS) | The provider | The provider | Whoever runs it |

### Good fit

- Parallel scraping or testing against sites that tolerate Tor
- Seeing how a site or app behaves from another country
- Giving each worker its own isolated circuit and exit IP
- Privacy for your own traffic, and learning how rotating proxy gateways work
- A free stand-in while you build and test code you will later point at a paid provider

### Poor fit

- Sites with strong anti-bot systems, or that block Tor outright
- Logins, payments or anything where an IP flagged as Tor causes trouble
- Needing IPs that look like real home users (use a paid residential provider for that)
- High bandwidth or low latency work

## Quickstart

```bash
git clone https://github.com/leomuguchia/Torlanes.git
cd Torlanes && sudo ./install.sh

sudo torlanes up 20 -c us     # 20 isolated Tor instances, exits in the US only
sudo torlanes gateway on      # one rotating endpoint on 127.0.0.1:9000
sudo torlanes gateway test    # no username rotates, one username sticks
```

Requirements: Debian or Ubuntu with systemd, and root for `up`, `down`, `gateway` and `rotate`. torlanes installs `tor`, `curl` and `python3` if they are missing.

## Rotation

The gateway is one SOCKS5 address in front of the whole pool.

| You send | You get |
|---|---|
| No SOCKS username | A fresh circuit and a random instance on every connection |
| A SOCKS username | A sticky session: the same username keeps the same instance and circuit |

```bash
curl -x socks5h://127.0.0.1:9000 https://api.ipify.org          # new IP each call
curl -x socks5h://job-42:x@127.0.0.1:9000 https://api.ipify.org  # same IP while you reuse job-42
```

```python
# pip install requests[socks]
import uuid, requests
rotating = "socks5h://127.0.0.1:9000"
sticky   = f"socks5h://{uuid.uuid4().hex}:x@127.0.0.1:9000"   # one session per job
requests.get("https://api.ipify.org", proxies={"http": rotating, "https": rotating})
```

How it works: Tor builds a separate circuit for every distinct SOCKS username (`IsolateSOCKSAuth`). The gateway adds a random username when you send none, and passes yours through when you do. It does not track which IP it gave you, so, like paid gateways, a new IP is very likely but not guaranteed. Two requests can land on the same exit, more often with a small country filter. A new circuit also costs a second or two on first use.

Prefer a fixed IP per worker? Proxy `i` listens on `127.0.0.1:9050+i`.

The older `lb` command (a plain HAProxy balancer with no rotation) is **legacy**: it still works but is removed in 2.0. It and the gateway both default to port 9000, so they cannot run at the same time on the same port. Turn one off, or give one another port (`sudo torlanes lb on 9001`).

## Spread mode (no neighbors)

Many exits sit in the same /24, so different IPs can still look like one network. In spread mode, requests running at the same time never share an exit IP or a /24 neighborhood. It is off by default, and applies to the gateway.

```bash
sudo torlanes gateway on
sudo torlanes gateway spread on
torlanes gateway spread usable      # spread=5 neighbors=10
sudo torlanes gateway spread off    # back to normal rotation
```

| Request | Shares a /24 with another live request | Shares an exit IP with another live request |
|---|---|---|
| Default | Never | Never |
| SOCKS password `neighbors` | Only when no free /24 is left | Never |

```bash
curl -x socks5h://127.0.0.1:9000 https://api.ipify.org                   # spread
curl -x socks5h://:neighbors@127.0.0.1:9000 https://api.ipify.org        # neighbors OK
curl -x socks5h://job-42:neighbors@127.0.0.1:9000 https://api.ipify.org  # sticky, neighbors OK
```

Some libraries reject an empty username. Use a sticky username with them.

`usable` shows how many requests can run at once: `spread` by default, `neighbors` when neighbors are allowed. Beyond that, requests wait `GW_WAIT` seconds (10), at most `GW_MAX_WAITING` (100) at once, then get SOCKS reply `2` (not allowed). SOCKS cannot carry a message, so workers read the numbers from `usable`. Tunnels silent for `GW_IDLE` seconds (300) are dropped.

Turn it off when you need speed or more requests at once than `usable` allows.

**For the best results, don't filter by country.** No filter offers every exit, so it can never give fewer /24s than a filter. A list of countries beats one country, and a large one such as the US or Germany usually beats a small one. More relays does not always mean more /24s or more speed, so compare with `usable`.

Limits:

- "Never" covers requests running at the same time. Later requests can get an earlier IP again.
- A sticky username shares its IP across its own connections, and waits if its instance or /24 is taken.
- Addresses come from the consensus. A relay can exit from another address, and IPv6 is not covered. Check with `sudo torlanes gateway test 20`.
- Per-worker ports are restricted to their instance's exits too.
- Smaller exits get more traffic, so speed drops. Fixed exit sets weaken anonymity, and some destination ports may fail.
- Exits are reassigned on `up`, `country` and `gateway sync`. Tunnels open at that moment keep their old exit, so a repeat is possible until they close.

## Exit country

```bash
sudo torlanes up 20 -c us        # US exits only
sudo torlanes up 20 -c de,gb     # several countries
sudo torlanes country fr         # change it on the running pool
sudo torlanes country off        # any exit again
sudo torlanes country            # show the filter and how many exit relays match
```

Codes are two-letter ISO (`gb`, not `uk`). The filter sets `ExitNodes` and `StrictNodes 1`, so if a country has no exits right now, circuits fail instead of falling back. torlanes counts matching relays and warns when there are none, or fewer than your instances. Small countries have few exits, so expect repeated IPs. The filter applies to the whole pool, not per request.

`sudo torlanes test` checks every exit IP against Tor's own geoip database, the same one the filter uses.

## Commands

| Command | What it does |
|---|---|
| `up <N> [-c CC]` | Make the pool exactly N proxies. Safe to re-run; scales up and down. |
| `down` | Stop and remove every instance. |
| `country [CC\|off]` | Show, change or clear the exit country on the running pool. |
| `gateway on\|off\|sync\|status\|test` | The rotating endpoint (default `127.0.0.1:9000`). |
| `gateway spread on\|off\|status\|usable` | Spread mode: no shared IP or /24 between live requests. |
| `status [-v\|-w\|-s]` | Health heatmap. `-v` table, `-w` live, `-s` one line. |
| `rotate [port\|all]` | Ask for fresh circuits (NEWNYM). |
| `test` | Probe each proxy: distinct exit IPs, how many are in your country filter. |
| `test rotate [port\|all]` | Exit IP before and after NEWNYM. |
| `test unique [N] [port]` | N parallel requests: shared identity vs a unique username each. |
| `lb on\|off\|sync\|status\|test` | **Legacy** (removed in 2.0). Plain HAProxy load balancer, no rotation. Use `gateway`. |
| `update [--check] [-y]` | Check for and install a newer release. |
| `version` | Print the installed version. |

## Updating

torlanes uses [semantic versioning](https://semver.org). Release notes are in [CHANGELOG.md](CHANGELOG.md).

```bash
torlanes version             # what you have
torlanes update --check      # is there a newer release?
sudo torlanes update         # install it (asks first; -y skips the prompt)
```

It only checks when you run `update`. Your pool and settings are left alone, and a running gateway is refreshed.

If you installed from a clone, or have a version older than 1.1.0 (before `update` existed):

```bash
cd Torlanes && git pull && sudo ./install.sh
```

## Using the per-worker proxies

Proxy `i` listens on port `9050 + i`. Use `socks5h` (not `socks5`) so DNS also goes through Tor.

```bash
curl --socks5-hostname 127.0.0.1:9055 https://check.torproject.org/api/ip
```

```js
// npm i socks-proxy-agent
import { SocksProxyAgent } from "socks-proxy-agent";
const agent = new SocksProxyAgent(`socks5h://127.0.0.1:${9050 + workerId}`);
```

Everything listens on `127.0.0.1` only. To reach it from another machine, use an SSH tunnel or a private network (WireGuard, Tailscale). Do not bind to `0.0.0.0` without a firewall, or you have an open proxy.

## Config

Set as environment variables (use `sudo -E` to keep them):

| Variable | Default | Meaning |
|---|---|---|
| `START_PORT` | `9050` | First SOCKS port |
| `CTRL_BASE` | `9150` | First control port |
| `BATCH` | `10` | Instances started per batch |
| `BATCH_SLEEP` | `5` | Seconds between batches |
| `BOOT_TIMEOUT` | `300` | Max seconds to wait for bootstrap |
| `TEST_PAR` | `10` | Parallel probes during `test` |
| `ROTATE_WAIT` | `11` | Seconds `test rotate` waits after NEWNYM |
| `GW_PORT` / `GW_BIND` | `9000` / `127.0.0.1` | Gateway address |
| `LB_PORT` / `LB_ALGO` | `9000` / `leastconn` | Load balancer port and algorithm |
| `NO_COLOR` | unset | Set to 1 for plain output |

Past 100 proxies, raise `CTRL_BASE` so control ports don't overlap SOCKS ports, e.g. `CTRL_BASE=9500 sudo -E torlanes up 150`.

## Limits

- RAM is the real limit: budget roughly 50 to 100 MB per instance (about 60 to 80 on an 8 GB machine).
- Tor delays circuit rotation (NEWNYM) to about once per 10 seconds per instance. Per-request rotation through the gateway does not use NEWNYM, so it is not limited.
- Exits are public Tor relays, so some sites block them. Throughput is low next to a normal proxy.
- The exit relay can read unencrypted traffic. Use HTTPS.

## Already running Tor?

torlanes turns off the default `tor.service` and `tor@default.service` because they use port 9050, which proxy 0 needs. Your `/etc/tor/torrc` is not deleted. If you depend on the default service, don't run this on that machine, or change `START_PORT`.

## Responsible use

Tor exit relays are run by volunteers, and heavy scraping from them gets exits blocked for everyone. Respect site terms and rate limits, and don't use torlanes for abuse or anything illegal. Exits are shared infrastructure.

## Project layout

```
torlanes/
├── bin/torlanes       entrypoint: finds lib/, loads the modules, runs main
├── lib/
│   ├── config.sh      defaults and env overrides, VERSION
│   ├── ui.sh          colors, progress bars, message helpers
│   ├── geo.sh         exit country filter, geoip lookups, exit counts
│   ├── instance.sh    create/destroy one Tor instance, wait for bootstrap
│   ├── pool.sh        up / down (scaling), country
│   ├── status.sh      heatmap, table, --watch, --short
│   ├── rotate.sh      fresh circuits (NEWNYM)
│   ├── probe.sh       exit-IP tests (pool, rotate, unique, gateway)
│   ├── lb.sh          optional HAProxy load-balanced endpoint
│   ├── gateway.sh     rotating gateway: systemd service, sync, status
│   ├── gateway.py     the gateway itself (standard-library Python)
│   ├── spread.sh      spread mode: separate exits per instance
│   ├── update.sh      update / --check
│   └── cli.sh         help text and command dispatch
├── tests/             smoke.sh (shell) and test_gateway.py (gateway)
├── install.sh         install / uninstall (also behind `make install`)
├── Makefile           check, lint, test, install
├── CHANGELOG.md
├── CONTRIBUTING.md
└── LICENSE
```

## Contributing

Issues and PRs are welcome, big or small. Run `make check` before opening a PR. See [CONTRIBUTING.md](CONTRIBUTING.md) for setup, tests, ideas to pick up, and how releases work.

## License

MIT. See [LICENSE](LICENSE).
