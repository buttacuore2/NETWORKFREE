"""Fixed loopback destinations. Root preserves V3 raw SSH upgrades."""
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
            ssh22 = b'x-real-host: 127.0.0.1:22' in head.lower().split(b'\r\n')
            target = head.split(b' ', 2)[1].split(b'?', 1)[0]
            if not head.startswith(b'GET ') or target not in (b'/', b'/ssh', b'/ovpn'):
                return
            path.write(b'HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n')
            await path.drain()
        else:
            ssh22 = peer.request_headers.get('X-Real-Host') == '127.0.0.1:22'
            target = path.split('?', 1)[0].encode()
            if target not in (b'/ovpn', b'/ssh'):
                await peer.close(code=1008)
                return

        port = 1194 if target == b'/ovpn' else (22 if ssh22 else 69)
        prefix = b''
        if target == b'/':
            # Server-first SSH needs a banner. Buffer fragmented client prefixes.
            try:
                prefix = await asyncio.wait_for(peer.readexactly(3), 1.5)
            except asyncio.TimeoutError:
                # StreamReader retains bytes consumed by an incomplete read.
                pass
            except asyncio.IncompleteReadError:
                return
            if (prefix and 14 <= int.from_bytes(prefix[:2], 'big') <= 4096
                    and prefix[2] in (0x38, 0x50)):
                port = 1194
        reader, writer = await asyncio.wait_for(
            asyncio.open_connection('127.0.0.1', port), 5)
        if prefix:
            writer.write(prefix)
            await writer.drain()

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
