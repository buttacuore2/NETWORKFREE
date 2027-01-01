"""Run with Python 3.8+ on the client computer before opening the matching profile."""
import argparse
import asyncio
import ssl

parser = argparse.ArgumentParser()
parser.add_argument("mode", choices=["tls", "ws", "wss"])
parser.add_argument("host")
args = parser.parse_args()


async def copy(reader, writer):
    while True:
        block = await reader.read(32768)
        if not block:
            return
        writer.write(block)
        await writer.drain()


async def connect(local, output):
    upstream = None
    tasks = []
    try:
        secure = args.mode != "ws"
        remote, upstream = await asyncio.wait_for(asyncio.open_connection(
            args.host, family=2, port=443 if secure else 80,
            ssl=ssl.create_default_context() if secure else None), 15)
        if args.mode != "tls":
            request = ("GET /ovpn HTTP/1.1\r\nHost: " + args.host +
                       "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")
            upstream.write(request.encode("ascii"))
            await upstream.drain()
            head = await asyncio.wait_for(remote.readuntil(b"\r\n\r\n"), 10)
            if not head.startswith(b"HTTP/1.1 101 "):
                raise ConnectionError(head.splitlines()[0])
        tasks = [asyncio.create_task(copy(local, upstream)),
                 asyncio.create_task(copy(remote, output))]
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        output.close()
        if upstream:
            upstream.close()


async def main():
    server = await asyncio.start_server(connect, "127.0.0.1", 11194)
    print("127.0.0.1:11194 ->", args.mode, args.host)
    await server.serve_forever()


asyncio.run(main())
