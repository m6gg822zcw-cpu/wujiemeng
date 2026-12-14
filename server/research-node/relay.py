"""SSH-only, loopback HTTP CONNECT service for Wujiemeng research."""
import asyncio
import ipaddress
import re
import socket
import time

PORT = 18766
MAX_CLIENTS = 48
HEADER_LIMIT = 8192
TARGET = re.compile(rb"CONNECT ([a-zA-Z0-9.-]{1,253}):443 HTTP/1\.[01]")
LABEL = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
active = 0


def parse_host(request):
    match = TARGET.fullmatch(request.split(b"\r\n", 1)[0])
    if not match:
        raise ValueError("Invalid target")
    host = match[1].decode("ascii").lower().rstrip(".")
    labels = host.split(".")
    if (len(labels) < 2 or not all(map(LABEL.fullmatch, labels))
            or labels[-1].isdigit() or labels[-1] in {"local", "internal", "localhost", "home", "lan", "onion", "invalid"}):
        raise ValueError("Public HTTPS hostname required")
    return host


def public_ip(address):
    ip = ipaddress.ip_address(address)
    if (not ip.is_global or ip.is_multicast or ip.is_reserved or ip.is_loopback
            or ip.is_link_local or ip.is_unspecified or ip.is_private):
        return False
    if ip.version == 6:
        return (ip in ipaddress.ip_network("2000::/3") and ip.sixtofour is None
                and ip.teredo is None and ip.ipv4_mapped is None)
    return not (ip in ipaddress.ip_network("192.0.0.0/24")
                or ip in ipaddress.ip_network("192.88.99.0/24")
                or ip in ipaddress.ip_network("168.63.129.16/32"))


async def connect(host):
    # Resolve once on the node and connect to the validated numeric address.
    records = await asyncio.get_running_loop().getaddrinfo(
        host + ".", 443, type=socket.SOCK_STREAM, proto=socket.IPPROTO_TCP)
    addresses = list(dict.fromkeys(row[4][0] for row in records))
    if not addresses or any(not public_ip(a) for a in addresses):
        raise ValueError("Non-public resolution")
    for address in addresses[:4]:
        try:
            return await asyncio.wait_for(asyncio.open_connection(address, 443), 3.5)
        except (OSError, asyncio.TimeoutError):
            pass
    raise OSError("Remote connection unavailable")


async def exchange(client, writer, remote, upstream):
    last = time.monotonic()

    async def pump(reader, dest):
        nonlocal last
        while True:
            data = await reader.read(65536)
            if not data:
                return
            last = time.monotonic()
            dest.write(data)
            await dest.drain()

    async def idle():
        while True:
            delay = last + 90 - time.monotonic()
            if delay <= 0:
                return
            await asyncio.sleep(delay)

    tasks = [asyncio.create_task(coro) for coro in
             (pump(client, upstream), pump(remote, writer), idle())]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


async def accept(reader, writer):
    global active
    if active >= MAX_CLIENTS:
        writer.close()
        return
    active += 1
    upstream = None
    try:
        request = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 8)
        try:
            host = parse_host(request)
            remote, upstream = await asyncio.wait_for(connect(host), 12)
        except ValueError:
            status = b"403 Forbidden"
        except (OSError, asyncio.TimeoutError):
            status = b"502 Bad Gateway"
        else:
            status = b"200 Connection Established"
        headers = b"HTTP/1.1 " + status + b"\r\nX-Wujie-Node: 1\r\n"
        if upstream is None:
            headers += b"Content-Length: 0\r\nConnection: close\r\n"
        writer.write(headers + b"\r\n")
        await writer.drain()
        if upstream is not None:
            await exchange(reader, writer, remote, upstream)
    except (OSError, asyncio.TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError):
        pass
    finally:
        if upstream is not None:
            upstream.close()
        writer.close()
        active -= 1


async def main():
    server = await asyncio.start_server(accept, "127.0.0.1", PORT, limit=HEADER_LIMIT)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
