#!/usr/bin/env python3
import functools
import http.server
import pathlib
import sys

here = pathlib.Path(__file__).resolve().parent
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(here / "fixtures"))
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
pathlib.Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
