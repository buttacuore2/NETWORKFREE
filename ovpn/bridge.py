"""Loopback only. Both transports have a fixed OpenVPN destination."""
import asyncio
import websockets


async def relay(read, send):
    while True:
        data = await asyncio.wait_for(read(), 180)
        if not data or not isinstance(data, bytes):
            return
        await send(data)


async def bridge(peer, path=None):
    raw = isinstance(peer, asyncio.StreamReader)
    writer = None
    tasks = []
    try:
        if raw:
            head = await asyncio.wait_for(peer.readuntil(b'\r\n\r\n'), 8)
            if not head.startswith(b'GET /ovpn '):
                return
            path.write(b'HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n')
        reader, writer = await asyncio.open_connection('127.0.0.1', 1194)

        async def upstream(data):
            writer.write(data)
            await writer.drain()

        async def downstream(data):
            if raw:
                path.write(data)
                await path.drain()
            else:
                await peer.send(data)

        tasks = [asyncio.create_task(relay(lambda: reader.read(32768), downstream)),
                 asyncio.create_task(relay((lambda: peer.read(32768)) if raw else peer.recv, upstream))]
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        if writer:
            writer.close()
        if raw:
            path.close()


async def main():
    legacy = await asyncio.start_server(bridge, '127.0.0.1', 701)
    async with websockets.serve(bridge, '127.0.0.1', 702, compression=None):
        await legacy.serve_forever()


asyncio.run(main())
