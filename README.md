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

torlanes doctor               # optional: check this machine first (read-only, no root)
sudo torlanes up 20 -c us     # 20 isolated Tor instances, exits in the US only
sudo torlanes gateway on      # one rotating endpoint on 127.0.0.1:9000
sudo torlanes gateway test    # no username rotates, one username sticks
```

Requirements: Debian or Ubuntu with systemd, and root for `up`, `down`, `gateway` and `rotate`. torlanes installs `tor`, `curl` and `python3` if they are missing.

Calling it from code? See [docs/USAGE.md](docs/USAGE.md) for the rotation model, retries, concurrency and Python and Node examples.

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

How it works: Tor builds a separate circuit for every distinct SOCKS username (`IsolateSOCKSAuth`). The gateway adds a random username when you send none, and passes yours through when you do. It does not track which IP it gave you, so, like paid gateways, a new IP is very likely but not guaranteed. Two requests can land on the same exit, more often with a small country filter. A new circuit also costs a few seconds on first use.

Keep-alive defeats rotation: a client that reuses one connection (`requests.Session`, `httpx.Client`) keeps one circuit and one IP. Use a new connection per request when you want rotation.

### Retrying a failed request

A sticky username maps to the same circuit, so retrying with the same name can hit the same bad circuit. Retry with a fresh identity:

```python
import uuid, requests

def get(url, job, tries=3):
    last = None
    for attempt in range(tries):
        name = job if attempt == 0 else f"{job}-{uuid.uuid4().hex[:6]}"   # fresh name on retries
        p = f"socks5h://{name}:x@127.0.0.1:9000"
        try:
            r = requests.get(url, proxies={"http": p, "https": p}, timeout=30)
            if r.status_code < 500 and r.status_code not in (403, 429):
                return r
            last = r.status_code
        except requests.RequestException as e:
            last = e
    raise RuntimeError(f"gave up: {last}")
```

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
| `doctor [--live]` | Read-only check of this machine, the pool and the gateway. `--live` sends real requests. |
| `status [-v\|-w\|-s]` | Health heatmap. `-v` table, `-w` live, `-s` one line. |
| `rotate [port\|all]` | Ask for fresh circuits (NEWNYM). |
| `test` | Probe each proxy: distinct exit IPs and /24 networks, how many are in your country filter. |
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

## Doctor

`torlanes doctor` is one read-only command for "is this set up right?". It changes nothing, needs no root, and always finishes with a summary. Warnings never make it fail.

- **This machine:** Debian or Ubuntu, systemd, `tor`, `curl` and `python3` (with versions), the geoip database, the default `tor` service that would fight for port 9050, free ports, and how much RAM is left (about 75 MB per instance).
- **Pool:** how many instances run and are ready, and whether your country filter has enough exits. Use `sudo` to see bootstrap progress and the exit count.
- **Gateway:** whether the service is up, listening, and in step with the pool.
- **`--live`:** sends a real request through one instance and through the gateway.

Run it before your first `up`, and any time something looks off. For the live per-instance heatmap use `status`, and for measuring IPs use `test`.

## Known limitations

- **Exit IPs are public.** Tor exits are on a published list, so strict sites often block or challenge them. See "What kind of IPs do you get?".
- **A new circuit is slow.** The first request on a fresh circuit takes a few seconds (roughly 2 to 4). Reusing a sticky name is much faster.
- **Some requests fail.** In benchmarks, roughly 1 in 10 requests failed under normal Tor conditions. Circuits and volunteer exits are less steady than a paid network, so plan for retries and use a fresh username on each retry (see above).
- **Small country filters can run dry.** `StrictNodes` means a country with few or no exits gives repeated IPs or failed circuits instead of falling back. `doctor` and `country` show the exit count.
- **Sticky sessions are not permanent.** Tor retires circuits after about 10 minutes of use, and the instance a name maps to can change when the pool changes size (`up`, `down`, an instance dying or recovering, `gateway sync`).
- **Not guaranteed unique.** Rotation is random selection, so two requests can share an exit, especially with a small pool or filter.
- **/24 diversity is counted, not enforced** (except in spread mode). `test` reports distinct /24 networks. Grouping by ASN would need an ASN database, which torlanes does not ship (Tor's geoip is country-level only). A MaxMind ASN dependency would be a welcome contribution.
- **RAM is the real limit:** roughly 50 to 100 MB per instance.
- **NEWNYM is rate limited** by Tor to about once per 10 seconds per instance. Gateway rotation does not use NEWNYM, so it is not affected.
- **The exit relay can read unencrypted traffic.** Use HTTPS.
- **IPv4 only** for geoip and /24 reporting.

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
│   ├── doctor.sh      read-only checks for the machine, pool and gateway
│   └── cli.sh         help text and command dispatch
├── docs/USAGE.md      using the gateway from code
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
