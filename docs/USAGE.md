# Using torlanes from code

A cheat sheet for talking to the gateway (`127.0.0.1:9000` by default). Start it with `sudo torlanes gateway on`.

## The model: username = identity = circuit

Tor gives each distinct SOCKS username its own circuit, and a circuit has one exit IP. The gateway builds on that:

| You send | What happens |
|---|---|
| No username | A fresh circuit on every new connection |
| A username | A sticky session: the same username keeps the same instance and circuit |
| A new username | A new circuit, so almost always a new IP |

So "give me a new IP" means "use a new identity", and "keep my IP" means "reuse the username". There is no rotate call to make.

## Pick a mode

| You want | Do this |
|---|---|
| A different IP for every request | No username |
| One IP for a whole job (login, pagination, a cart) | A username per job, like `job-42` |
| A retry that avoids a bad circuit | A new username, or none (see below) |

Use `socks5h://`, not `socks5://`, so DNS is resolved through Tor. Some libraries reject an empty username. Use a throwaway name with them.

## Connection reuse defeats rotation

An identity is attached to a TCP connection. If your client keeps the connection open and reuses it (keep-alive), every request on it goes out of the same circuit and the same IP, however the gateway is set up.

The usual culprits are `requests.Session`, `httpx.Client`, any agent with keep-alive, and `curl` fetching several URLs in one command. The fix is a new connection per request: use the one-shot functions, or build a new client each time.

```python
import requests

P = "socks5h://127.0.0.1:9000"
proxies = {"http": P, "https": P}

# New connection each call, so a new IP each call
for _ in range(3):
    print(requests.get("https://api.ipify.org", proxies=proxies, timeout=30).text)

# One Session reuses its connection, so all three print the same IP
s = requests.Session()
s.proxies = proxies
for _ in range(3):
    print(s.get("https://api.ipify.org", timeout=30).text)
```

Reuse is also useful: a `Session` with a sticky username is how you keep one IP for a whole job.

## Retrying a failed request

Tor circuits fail more often than a normal proxy. A sticky username maps to the same instance and circuit, so retrying with the same name can hit the same bad circuit. Retry with a fresh identity instead.

```python
import requests

GATEWAY = "127.0.0.1:9000"
RETRY_ON = {403, 429, 502, 503}


def proxies(name=None):
    auth = f"{name}:x@" if name else ""
    p = f"socks5h://{auth}{GATEWAY}"
    return {"http": p, "https": p}


def fetch(url, job=None, tries=3):
    """First try uses the job's sticky name, retries get a new name each time."""
    last = None
    for attempt in range(tries):
        name = None
        if job:
            name = job if attempt == 0 else f"{job}-r{attempt}"
        try:
            r = requests.get(url, proxies=proxies(name), timeout=30)
            if r.status_code not in RETRY_ON:
                return r
            last = f"HTTP {r.status_code}"
        except requests.RequestException as e:
            last = e
    raise RuntimeError(f"gave up after {tries} tries: {last}")
```

Plan for failures. In benchmarks roughly 1 in 10 requests failed under normal Tor conditions, so retry on timeouts, connection errors and the status codes your target uses to turn you away. If every retry fails, the exit IPs may simply be blocked by that site (see the README on what kind of IPs these are).

## How many requests at once

These are starting points, so tune them against your own failure rate.

- Start with concurrency about equal to your instance count, then raise it in steps while watching your failure rate. Every in-flight request with its own identity needs its own circuit, and a brand new circuit takes a few seconds, so going far above the pool size mostly queues up inside Tor.
- Reusing a sticky name is much cheaper than a new one, because the circuit already exists.
- In spread mode, stay at or below the `spread=` number from `torlanes gateway spread usable`. Requests beyond it wait `GW_WAIT` seconds and then fail with SOCKS reply 2 (not allowed).
- A bigger pool means more circuits in flight at once and more distinct exits. It costs roughly 75 MB of RAM per instance (`torlanes doctor` estimates what fits).
- Run `torlanes gateway test 50` after changing the pool. It shows how many IPs and /24 networks you really get.

```python
from concurrent.futures import ThreadPoolExecutor

# fetch() is from the retry example above
with ThreadPoolExecutor(max_workers=20) as pool:
    pages = list(pool.map(lambda i: fetch("https://api.ipify.org").text, range(100)))
print(len(set(pages)), "distinct IPs")
```

## Patterns

### curl

```bash
curl -x socks5h://127.0.0.1:9000 https://api.ipify.org           # new IP each run
curl -x socks5h://job-42:x@127.0.0.1:9000 https://api.ipify.org   # same IP for job-42
```

### Python, requests

```bash
pip install "requests[socks]"
```

See the examples above. Remember: no `Session` when you want rotation.

### Python, httpx

```bash
pip install "httpx[socks]"
```

```python
import httpx

GATEWAY = "socks5://127.0.0.1:9000"   # httpx sends the hostname to the proxy, so DNS stays on Tor

# One-shot call: new connection, new IP
print(httpx.get("https://api.ipify.org", proxy=GATEWAY, timeout=30).text)

# A Client reuses connections, so pair it with a sticky name
job = "socks5://job-42:x@127.0.0.1:9000"
with httpx.Client(proxy=job, timeout=30) as client:
    for _ in range(3):
        print(client.get("https://api.ipify.org").text)   # same IP each time
```

Older httpx versions take `proxies=` instead of `proxy=`.

### Node.js

```bash
npm i socks-proxy-agent
```

```js
import https from "node:https";
import { SocksProxyAgent } from "socks-proxy-agent";

// No name rotates. Pass one (like "job-42") for a sticky session.
function get(url, name) {
  const auth = name ? `${name}:x@` : "";
  const agent = new SocksProxyAgent(`socks5h://${auth}127.0.0.1:9000`, { keepAlive: false });
  return new Promise((resolve, reject) => {
    https
      .get(url, { agent }, (res) => {
        let body = "";
        res.on("data", (d) => (body += d));
        res.on("end", () => resolve(body));
      })
      .on("error", reject);
  });
}

console.log(await get("https://api.ipify.org"));
console.log(await get("https://api.ipify.org", "job-42"));
```

## Checklist

- `socks5h://`, so DNS goes through Tor
- New connection per request when you want rotation
- A username per job when you want one IP for a while
- A new username on retry
- Concurrency near the pool size to start, then adjust
- Expect some failures and some blocked sites
