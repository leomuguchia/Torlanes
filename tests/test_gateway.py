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


async def open_tunnel(port, user=None, password="x"):
    """Connect through the gateway and keep the tunnel open. Returns (writer, reply, reader)."""
    r, w = await asyncio.open_connection("127.0.0.1", port)
    if user is None and password == "x":
        w.write(b"\x05\x01\x00")
        await r.readexactly(2)
    else:
        u, pw = (user or "").encode(), password.encode()
        w.write(b"\x05\x02\x00\x02")
        await r.readexactly(2)
        w.write(b"\x01" + bytes([len(u)]) + u + bytes([len(pw)]) + pw)
        await r.readexactly(2)
    w.write(b"\x05\x01\x00\x01\x7f\x00\x00\x01\x00\x50")
    reply = await r.readexactly(10)
    return w, reply, r


async def exclusive_tests():
    seen = []
    ports = [19060, 19061, 19062]
    backs = [await fake_tor(p, seen) for p in ports]

    async def start(**kw):
        gw = gateway.Gateway(ports, exclusive=True, **kw)
        srv = await asyncio.start_server(gw.handle, "127.0.0.1", 0)
        return gw, srv, srv.sockets[0].getsockname()[1]

    async def drain(gw, *writers):
        for w in writers:
            w.close()
        for _ in range(100):
            if not gw.busy:
                return True
            await asyncio.sleep(0.01)
        return False

    gw, srv, gp = await start(wait=0.3)
    held = [(await open_tunnel(gp))[0] for _ in ports]
    check("exclusive: concurrent tunnels use distinct instances", len({p for p, _ in seen}) == 3)
    w, reply, _ = await open_tunnel(gp)
    check("exclusive: full pool refuses after wait", reply[1] == 2)
    w.close()
    w, reply, _ = await open_tunnel(gp, password="neighbors")
    check("neighbors flag never shares an instance", reply[1] == 2 and max(n for _, n in gw.busy.values()) == 1)
    w.close()
    pending = asyncio.create_task(open_tunnel(gp))
    await asyncio.sleep(0.05)
    check("exclusive: extra request queues", not pending.done() and gw.waiting == 1)
    seen.clear()
    freed = sorted(gw.busy)
    held.pop().close()
    w, reply, _ = await asyncio.wait_for(pending, 2)
    check("exclusive: queued request gets the freed instance", reply[1] == 0 and seen[0][0] in freed)
    check("exclusive: all leases released", await drain(gw, w, *held))

    seen.clear()
    a = (await open_tunnel(gp, "job"))[0]
    b = (await open_tunnel(gp, "job"))[0]
    check("exclusive: one session shares its instance", len({p for p, _ in seen}) == 1 and len(gw.busy) == 1)
    c = (await open_tunnel(gp))[0]
    d = (await open_tunnel(gp))[0]
    check("exclusive: others avoid the session's instance", len({p for p, _ in seen}) == 3)
    check("exclusive: session leases released", await drain(gw, a, b, c, d))
    srv.close()

    # 19060 and 19061 share a /24, 19062 has its own: 2 spread, 3 with neighbors
    shared = {19060: "10.0.0.0/24", 19061: "10.0.0.0/24", 19062: "10.0.1.0/24"}
    gw, srv, gp = await start(wait=0.1, groups=shared)
    held = [(await open_tunnel(gp))[0] for _ in range(2)]
    check("groups: default uses one port per /24", {gw.group(p) for p in gw.busy} == set(shared.values()))
    w, reply, _ = await open_tunnel(gp)
    check("groups: default refuses a repeated /24", reply[1] == 2)
    w.close()
    held.append((await open_tunnel(gp, password="neighbors"))[0])
    check("neighbors flag allows a repeated /24 on another instance",
          len(gw.busy) == 3 and all(n == 1 for _, n in gw.busy.values()))
    w, reply, _ = await open_tunnel(gp, password="neighbors")
    check("neighbors flag still capped at the instances", reply[1] == 2)
    check("groups: released", await drain(gw, w, *held))
    check("counts message", gw.counts() == "2 spread, 3 with neighbors")
    check("ports file parsing",
          gateway.parse_ports_file("9050 b1\n9051\n") == ([9050, 9051], {9050: "b1", 9051: "9051"}))
    srv.close()

    gw, srv, gp = await start(wait=5, max_waiting=0)
    held = [(await open_tunnel(gp))[0] for _ in ports]
    w, reply, _ = await asyncio.wait_for(open_tunnel(gp), 1)
    check("max waiting: refused at once", reply[1] == 2)
    await drain(gw, w, *held)
    srv.close()

    gw, srv, gp = await start(idle_timeout=0.2)
    w, _, r = await open_tunnel(gp)
    try:
        data = await asyncio.wait_for(r.read(1), 2)
    except ConnectionError:
        data = b""
    await asyncio.sleep(0.05)
    check("idle tunnel is dropped and released", data == b"" and not gw.busy)
    w.close()
    srv.close()

    backs[0].close()
    await backs[0].wait_closed()
    gw, srv, gp = await start(wait=0.5)
    results = []
    for _ in range(6):
        w, reply, _ = await open_tunnel(gp)
        results.append(reply[1])
        await drain(gw, w)
    check("exclusive: dead instance skipped, no leaked lease", results == [0] * 6 and not gw.busy)
    srv.close()
    for s in backs[1:]:
        s.close()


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

    await exclusive_tests()


asyncio.run(main())
print(f"\n  gateway tests: {fails} failed")
sys.exit(1 if fails else 0)
