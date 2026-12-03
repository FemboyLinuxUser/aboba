#!/usr/bin/env python3
"""TCP proxy from the compose bridge gateway to a host-loopback service."""

import asyncio
import os
import sys


def required_env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        print(f"{name} is required", file=sys.stderr, flush=True)
        sys.exit(1)
    return value


async def pump(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    while data := await reader.read(65536):
        writer.write(data)
        await writer.drain()


async def close_writer(writer: asyncio.StreamWriter) -> None:
    writer.close()
    try:
        await writer.wait_closed()
    except (ConnectionError, BrokenPipeError):
        pass


async def handle_client(client_reader: asyncio.StreamReader, client_writer: asyncio.StreamWriter) -> None:
    backend_host = required_env("BACKEND_HOST")
    backend_port = int(required_env("BACKEND_PORT"))
    try:
        backend_reader, backend_writer = await asyncio.open_connection(backend_host, backend_port)
    except OSError as error:
        print(f"backend connection failed: {error}", file=sys.stderr, flush=True)
        await close_writer(client_writer)
        return

    tasks = [
        asyncio.create_task(pump(client_reader, backend_writer)),
        asyncio.create_task(pump(backend_reader, client_writer)),
    ]
    _, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    for task in pending:
        task.cancel()
    await asyncio.gather(*tasks, return_exceptions=True)
    await asyncio.gather(close_writer(client_writer), close_writer(backend_writer))


async def main() -> None:
    bind_host = required_env("PROXY_BIND_HOST")
    bind_port = int(required_env("PROXY_BIND_PORT"))
    server = None
    for attempt in range(60):
        try:
            server = await asyncio.start_server(handle_client, bind_host, bind_port)
            break
        except OSError as error:
            if attempt == 59:
                raise
            print(f"waiting for {bind_host} to exist: {error}", flush=True)
            await asyncio.sleep(1)
    if server is None:
        raise RuntimeError("unreachable proxy startup state")
    addresses = ", ".join(str(sock.getsockname()) for sock in server.sockets or [])
    print(f"host loopback proxy listening on {addresses}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
