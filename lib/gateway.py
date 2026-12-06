#!/usr/bin/env python3
"""torlanes gateway: one SOCKS5 address in front of the Tor pool.

No SOCKS username   -> every connection gets a fresh circuit (random instance, random username).
With a SOCKS username -> sticky session: the same username keeps the same instance and circuit.

It works because Tor isolates circuits per SOCKS username (IsolateSOCKSAuth).

--exclusive (spread mode): one owner per instance at a time. The shell side gives each instance its own
exit addresses, so concurrent owners never share a listed address. Ports in the same group share
a /24; an owner only gets one while its group is idle, unless it sends SOCKS password "neighbors".
Standard library only.
"""
import argparse
import asyncio
import os
import random
import secrets
import sys
import time
import zlib

DEAD_FOR = 30          # seconds a failing instance is skipped
TRIES = 3              # instances tried per connection
TIMEOUT = 5            # backend connect and handshake timeout
FAIL_REPLY = b"\x05\x01\x00\x01\x00\x00\x00\x00\x00\x00"
REFUSED_REPLY = b"\x05\x02\x00\x01\x00\x00\x00\x00\x00\x00"   # nothing free
NET_ERRORS = (OSError, ConnectionError, asyncio.TimeoutError, asyncio.IncompleteReadError)


def parse_ports(text):
    return [int(t) for t in text.split() if t.isdigit()]


def parse_ports_file(text):
    """Lines of "port [group]" -> (sorted ports, {port: group}). Without a group a port is its own."""
    groups = {}
    for line in text.splitlines():
        t = line.split()
        if t and t[0].isdigit():
            groups[int(t[0])] = t[1] if len(t) > 1 else t[0]
    return sorted(groups), groups


def close(w):
    try:
        w.close()
    except OSError:
        pass


def log(msg):
    print("gateway: " + msg, file=sys.stderr, flush=True)


async def relay(cr, cw, br, bw, idle=0):
    """Copy both ways. With idle > 0, drop a tunnel that moves no data for that long."""
    last = time.monotonic()

    def touch():
        nonlocal last
        last = time.monotonic()

    async def watchdog():
        while True:
            left = last + idle - time.monotonic()
            if left <= 0:
                break
            await asyncio.sleep(left)
        for w in (cw, bw):
            w.transport.abort()

    task = asyncio.create_task(watchdog()) if idle > 0 else None
    try:
        await asyncio.gather(pipe(cr, bw, touch), pipe(br, cw, touch))
    finally:
        if task:
            task.cancel()
        close(bw)


async def read_request(r):
    head = await r.readexactly(4)
    atyp = head[3]
    if atyp == 1:
        rest = await r.readexactly(4)
    elif atyp == 4:
        rest = await r.readexactly(16)
    elif atyp == 3:
        n = await r.readexactly(1)
        rest = n + await r.readexactly(n[0])
    else:
        raise ConnectionError("bad address type")
    return head + rest + await r.readexactly(2)


async def pipe(src, dst, touch=None):
    try:
        while True:
            data = await src.read(65536)
            if not data:
                break
            if touch:
                touch()
            dst.write(data)
            await dst.drain()
    except NET_ERRORS:
        pass
    finally:
        close(dst)


class Gateway:
    def __init__(self, ports=(), ports_file=None, host="127.0.0.1", exclusive=False,
                 wait=10.0, max_waiting=100, idle_timeout=0, groups=None):
        self.ports = sorted(ports)
        self.ports_file = ports_file
        self.host = host
        self.dead = {}
        self._mtime = 0
        self.exclusive = exclusive
        self.wait = wait
        self.groups = dict(groups or {})   # port -> /24 group
        self.max_waiting = max_waiting
        self.idle_timeout = idle_timeout
        self.busy = {}          # port -> [owner, active connections]
        self.waiting = 0
        self._cond = None

    @property
    def cond(self):
        # created inside the running loop (Python < 3.10 binds it at construction)
        if self._cond is None:
            self._cond = asyncio.Condition()
        return self._cond

    def reload(self):
        """Re-read the ports file when it changes. True when it was re-read."""
        if not self.ports_file:
            return False
        try:
            m = os.stat(self.ports_file).st_mtime
            if m == self._mtime:
                return False
            with open(self.ports_file) as f:
                self.ports, self.groups = parse_ports_file(f.read())
            self._mtime = m
            return True
        except OSError:
            return False

    def usable(self, skip=()):
        """Healthy ports not in skip, or every port not in skip when none are healthy."""
        now = time.monotonic()
        live = [p for p in self.ports if p not in skip and self.dead.get(p, 0) <= now]
        return live or [p for p in self.ports if p not in skip]

    def pick(self, session, skip=()):
        live = self.usable(skip)
        if not live:
            return None
        if session:
            return live[zlib.crc32(session.encode()) % len(live)]
        return random.choice(live)

    def group(self, port):
        return self.groups.get(port, str(port))

    def candidate(self, session, owner, skip, neighbors=False):
        """A port this owner may use right now, or None. An instance never has two owners."""
        taken = {self.group(p) for p, (o, _) in self.busy.items() if o != owner}
        if session:
            port = self.pick(session, skip)
            if port is None:
                return None
            held = self.busy.get(port)
            if held is not None:
                return port if held[0] == owner else None
            return port if neighbors or self.group(port) not in taken else None
        # busy healthy ports are worth waiting for, so filter busy after health
        free = [p for p in self.usable(skip) if p not in self.busy]
        fresh = [p for p in free if self.group(p) not in taken]
        if fresh:
            return random.choice(fresh)
        return random.choice(free) if neighbors and free else None

    def counts(self):
        return "%d spread, %d with neighbors" % (len({self.group(p) for p in self.ports}), len(self.ports))

    def take(self, port, owner):
        self.busy.setdefault(port, [owner, 0])[1] += 1
        return port

    async def lease(self, session, owner, skip, neighbors=False):
        """Reserve a port for owner, waiting if needed. None means refuse the request."""
        if not self.exclusive:
            return self.pick(session, skip)
        if not self.usable(skip):
            return None
        port = self.candidate(session, owner, skip, neighbors)
        if port is not None:
            return self.take(port, owner)

        async def queued():
            async with self.cond:
                port = await self.cond.wait_for(lambda: self.candidate(session, owner, skip, neighbors))
                return self.take(port, owner)

        if self.waiting >= self.max_waiting:
            log("refused: %d requests already waiting" % self.waiting)
            return None
        self.waiting += 1
        try:
            return await asyncio.wait_for(queued(), self.wait)
        except asyncio.TimeoutError:
            log("refused: nothing free after %ss (usable: %s)" % (self.wait, self.counts()))
            return None
        finally:
            self.waiting -= 1

    async def release(self, port):
        if not self.exclusive:
            return
        self.busy[port][1] -= 1
        if not self.busy[port][1]:
            del self.busy[port]
        await self.wake()

    async def wake(self):
        async with self.cond:
            self.cond.notify_all()

    async def client_handshake(self, r, w):
        """Returns (session name or None, neighbors flag), or False when refused."""
        head = await r.readexactly(2)
        if head[0] != 5:
            return False
        methods = await r.readexactly(head[1])
        if 2 in methods:
            w.write(b"\x05\x02")
            await w.drain()
            await r.readexactly(1)
            user = await r.readexactly((await r.readexactly(1))[0])
            password = await r.readexactly((await r.readexactly(1))[0])
            w.write(b"\x01\x00")
            await w.drain()
            return user.decode("utf-8", "replace") or None, password == b"neighbors"
        if 0 in methods:
            w.write(b"\x05\x00")
            await w.drain()
            return None, False
        w.write(b"\x05\xff")
        await w.drain()
        return False

    async def open_backend(self, port, user):
        r, w = await asyncio.wait_for(asyncio.open_connection(self.host, port), TIMEOUT)
        try:
            w.write(b"\x05\x01\x02")
            await w.drain()
            if await asyncio.wait_for(r.readexactly(2), TIMEOUT) != b"\x05\x02":
                raise ConnectionError("backend refused user/pass auth")
            w.write(b"\x01" + bytes([len(user)]) + user + b"\x01x")
            await w.drain()
            if await asyncio.wait_for(r.readexactly(2), TIMEOUT) != b"\x01\x00":
                raise ConnectionError("backend auth failed")
        except BaseException:
            close(w)
            raise
        return r, w

    async def handle(self, cr, cw):
        try:
            hello = await self.client_handshake(cr, cw)
            if hello is False:
                return
            session, neighbors = hello
            req = await read_request(cr)
            user = (b"s-" + session.encode())[:255] if session else b"r-" + secrets.token_hex(8).encode()
            owner = user if session else object()
            tried = []
            reply = FAIL_REPLY
            for _ in range(TRIES):
                port = await self.lease(session, owner, tried, neighbors)
                if port is None:
                    if self.exclusive and self.usable(tried):
                        reply = REFUSED_REPLY
                    break
                tried.append(port)
                try:
                    try:
                        br, bw = await self.open_backend(port, user)
                    except NET_ERRORS:
                        self.dead[port] = time.monotonic() + DEAD_FOR
                        continue
                    bw.write(req)
                    await bw.drain()
                    await relay(cr, cw, br, bw, self.idle_timeout if self.exclusive else 0)
                    return
                finally:
                    await self.release(port)
            cw.write(reply)
            await cw.drain()
        except NET_ERRORS:
            pass
        finally:
            close(cw)


async def serve(gw, bind, port):
    gw.reload()
    server = await asyncio.start_server(gw.handle, bind, port, backlog=1024)

    async def watch():
        while True:
            await asyncio.sleep(5)
            if gw.reload():
                await gw.wake()

    task = asyncio.create_task(watch())
    try:
        async with server:
            await server.serve_forever()
    finally:
        task.cancel()


def main():
    ap = argparse.ArgumentParser(description="torlanes rotating SOCKS5 gateway")
    ap.add_argument("--bind", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=9000)
    ap.add_argument("--ports-file", help="file with one Tor SOCKS port per line (re-read when it changes)")
    ap.add_argument("--ports", default="", help="space separated Tor SOCKS ports (alternative to --ports-file)")
    ap.add_argument("--exclusive", action="store_true", help="one owner per instance at a time")
    ap.add_argument("--wait", type=float, default=10, help="exclusive: seconds to wait for a free instance")
    ap.add_argument("--max-waiting", type=int, default=100, help="exclusive: queued requests allowed")
    ap.add_argument("--idle-timeout", type=float, default=300, help="exclusive: drop silent tunnels (0 = never)")
    a = ap.parse_args()
    gw = Gateway(parse_ports(a.ports), a.ports_file, exclusive=a.exclusive, wait=a.wait,
                 max_waiting=a.max_waiting, idle_timeout=a.idle_timeout)
    try:
        asyncio.run(serve(gw, a.bind, a.port))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
