"""Run with uv run --with 'mcp>=1.12,<2' python Bridge/test_bridge.py"""
import asyncio
import base64
import json
import os
from pathlib import Path
import secrets
import socket
import sys
import urllib.request
import urllib.error
import uuid
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

async def test():
    token = secrets.token_hex(32)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    env = dict(os.environ, SKYDIVE_TOKEN=token, SKYDIVE_PORT=str(port))
    params = StdioServerParameters(command=sys.executable, args=[str(Path(__file__).with_name("phone.py"))], env=env)
    frame = str(uuid.uuid4())
    png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
    def submit(secret):
        req = urllib.request.Request(f"http://127.0.0.1:{port}/decision",
            json.dumps(dict(frame=frame, png=png, goal="test")).encode(),
            {"Authorization": "Bearer " + secret})
        with urllib.request.urlopen(req, timeout=16) as response:
            return json.load(response)
    async with stdio_client(params) as streams, ClientSession(*streams) as client:
        await client.initialize()
        try:
            await asyncio.to_thread(submit, "bad")
        except urllib.error.HTTPError as error:
            assert error.code == 401
        else:
            raise AssertionError("Invalid token accepted")
        post = asyncio.create_task(asyncio.to_thread(submit, token))
        screen = await client.call_tool("phone_screen", {})
        assert screen.content[1].type == "image" and screen.content[1].data == png
        assert json.loads(screen.content[0].text)["frame"] == frame
        args = dict(frame=frame, action="tap", x=.5, y=.5)
        for bad in [dict(args, frame="stale"), dict(args, x=5), dict(args, action="type", text="\n")]:
            assert (await client.call_tool("phone_action", bad)).isError
        assert not (await client.call_tool("phone_action", args)).isError
        assert await post == args
        assert (await client.call_tool("phone_action", args)).isError
        print("MCP screenshot, action, authentication and stale-frame tests passed")

asyncio.run(test())
