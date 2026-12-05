#!/usr/bin/env python3
"""Gateway tests against fake Tor SOCKS backends. No Tor, root or network needed."""
import asyncio
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "lib"))
import gateway  # noqa: E402

fails = 0


def check(name, cond):
    global fails
    print(("  ok    " if cond else "  FAIL  ") + name)
    if not cond:
        fails += 1


async def fake_tor(port, seen):
    """Minimal Tor-like SOCKS5 server: user/pass auth, records the username, then echoes."""
    async def h(r, w):
        try:
            head = await r.readexactly(2)
            await r.readexactly(head[1])
            w.write(b"\x05\x02")
            await r.readexactly(1)
            user = await r.readexactly((await r.readexactly(1))[0])
            await r.readexactly((await r.readexactly(1))[0])
            seen.append((port, user.decode()))
            w.write(b"\x01\x00")
            await gateway.read_request(r)
            w.write(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
            await w.drain()
            while True:
                d = await r.read(1024)
                if not d:
                    break
                w.write(d)
                await w.drain()
        except gateway.NET_ERRORS:
            pass
        finally:
            w.close()
    return await asyncio.start_server(h, "127.0.0.1", port)


async def client(gw_port, user=None, ping=b"ping"):
    r, w = await asyncio.open_connection("127.0.0.1", gw_port)
    if user is None:
        w.write(b"\x05\x01\x00")
        method = await r.readexactly(2)
    else:
        u = user.encode()
        w.write(b"\x05\x02\x00\x02")
        method = await r.readexactly(2)
        w.write(b"\x01" + bytes([len(u)]) + u + b"\x01x")
        await r.readexactly(2)
    w.write(b"\x05\x01\x00\x01\x7f\x00\x00\x01\x00\x50")
    reply = await r.readexactly(10)
    w.write(ping)
    echo = await r.readexactly(len(ping))
    w.close()
    return method, reply, echo


async def main():
    seen = []
    backs = [await fake_tor(p, seen) for p in (19050, 19051, 19052)]
    gw = gateway.Gateway([19050, 19051, 19052])
    srv = await asyncio.start_server(gw.handle, "127.0.0.1", 0)
    gp = srv.sockets[0].getsockname()[1]

    m, reply, echo = await client(gp)
    check("no-auth client relays data", m == b"\x05\x00" and reply[1] == 0 and echo == b"ping")

    seen.clear()
    for _ in range(12):
        await client(gp)
    users = [u for _, u in seen]
    check("no username: new username every connection", len(set(users)) == 12)
    check("no username: random prefix", all(u.startswith("r-") for u in users))
    check("no username: spreads over instances", len({p for p, _ in seen}) > 1)

    seen.clear()
    for _ in range(6):
        await client(gp, user="job42")
    check("username: same instance every time", len({p for p, _ in seen}) == 1)
    check("username: same backend username", {u for _, u in seen} == {"s-job42"})

    seen.clear()
    await client(gp, user="job1")
    await client(gp, user="job2")
    check("different usernames get different backend usernames", len({u for _, u in seen}) == 2)

    backs[0].close()
    await backs[0].wait_closed()
    seen.clear()
    ok = 0
    for _ in range(10):
        _, reply, _ = await client(gp)
        ok += reply[1] == 0
    check("dead instance: requests still succeed", ok == 10)
    check("dead instance: never reached", all(p != 19050 for p, _ in seen))

    empty = gateway.Gateway([])
    srv2 = await asyncio.start_server(empty.handle, "127.0.0.1", 0)
    p2 = srv2.sockets[0].getsockname()[1]
    r, w = await asyncio.open_connection("127.0.0.1", p2)
    w.write(b"\x05\x01\x00")
    await r.readexactly(2)
    w.write(b"\x05\x01\x00\x01\x7f\x00\x00\x01\x00\x50")
    fail = await r.readexactly(10)
    w.close()
    check("no instances: clean SOCKS failure", fail[1] == 1)

    for s in backs[1:] + [srv, srv2]:
        s.close()


asyncio.run(main())
print(f"\n  gateway tests: {fails} failed")
sys.exit(1 if fails else 0)
