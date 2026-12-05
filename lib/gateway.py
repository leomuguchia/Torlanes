#!/usr/bin/env python3
"""torlanes gateway: one SOCKS5 address in front of the Tor pool.

No SOCKS username   -> every connection gets a fresh circuit (random instance, random username).
With a SOCKS username -> sticky session: the same username keeps the same instance and circuit.

It works because Tor isolates circuits per SOCKS username (IsolateSOCKSAuth).
Standard library only.
"""
import argparse
import asyncio
import os
import random
import secrets
import time
import zlib

DEAD_FOR = 30          # seconds a failing instance is skipped
TRIES = 3              # instances tried per connection
TIMEOUT = 5            # backend connect and handshake timeout
FAIL_REPLY = b"\x05\x01\x00\x01\x00\x00\x00\x00\x00\x00"
NET_ERRORS = (OSError, ConnectionError, asyncio.TimeoutError, asyncio.IncompleteReadError)


def parse_ports(text):
    return [int(t) for t in text.split() if t.isdigit()]


def close(w):
    try:
        w.close()
    except OSError:
        pass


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


async def pipe(src, dst):
    try:
        while True:
            data = await src.read(65536)
            if not data:
                break
            dst.write(data)
            await dst.drain()
    except NET_ERRORS:
        pass
    finally:
        close(dst)


class Gateway:
    def __init__(self, ports=(), ports_file=None, host="127.0.0.1"):
        self.ports = sorted(ports)
        self.ports_file = ports_file
        self.host = host
        self.dead = {}
        self._mtime = 0

    def reload(self):
        """Re-read the ports file when it changes (the shell side rewrites it on up/down)."""
        if not self.ports_file:
            return
        try:
            m = os.stat(self.ports_file).st_mtime
            if m == self._mtime:
                return
            with open(self.ports_file) as f:
                self.ports = sorted(parse_ports(f.read()))
            self._mtime = m
        except OSError:
            pass

    def pick(self, session, skip=()):
        now = time.monotonic()
        live = [p for p in self.ports if p not in skip and self.dead.get(p, 0) <= now]
        if not live:
            live = [p for p in self.ports if p not in skip]
        if not live:
            return None
        if session:
            return live[zlib.crc32(session.encode()) % len(live)]
        return random.choice(live)

    async def client_handshake(self, r, w):
        """Returns the session name, None for no session, or False when refused."""
        head = await r.readexactly(2)
        if head[0] != 5:
            return False
        methods = await r.readexactly(head[1])
        if 2 in methods:
            w.write(b"\x05\x02")
            await w.drain()
            await r.readexactly(1)
            user = await r.readexactly((await r.readexactly(1))[0])
            await r.readexactly((await r.readexactly(1))[0])
            w.write(b"\x01\x00")
            await w.drain()
            return user.decode("utf-8", "replace") or None
        if 0 in methods:
            w.write(b"\x05\x00")
            await w.drain()
            return None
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
            session = await self.client_handshake(cr, cw)
            if session is False:
                return
            req = await read_request(cr)
            user = (b"s-" + session.encode())[:255] if session else b"r-" + secrets.token_hex(8).encode()
            tried = []
            for _ in range(TRIES):
                port = self.pick(session, tried)
                if port is None:
                    break
                tried.append(port)
                try:
                    br, bw = await self.open_backend(port, user)
                except NET_ERRORS:
                    self.dead[port] = time.monotonic() + DEAD_FOR
                    continue
                bw.write(req)
                await bw.drain()
                await asyncio.gather(pipe(cr, bw), pipe(br, cw))
                return
            cw.write(FAIL_REPLY)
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
            gw.reload()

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
    a = ap.parse_args()
    gw = Gateway(parse_ports(a.ports), a.ports_file)
    try:
        asyncio.run(serve(gw, a.bind, a.port))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
