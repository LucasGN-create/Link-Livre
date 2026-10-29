#!/usr/bin/env python3
"""Serve only generated UHD fixtures on loopback for integration and app UI checks."""
import functools
import http.server
import pathlib
import sys

here = pathlib.Path(__file__).resolve().parent
port_file = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else here / "server-port.txt"
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(here / "fixtures"))
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
port_file.write_text(str(server.server_port))
print(f"http://127.0.0.1:{server.server_port}/master.m3u8", flush=True)
server.serve_forever()
