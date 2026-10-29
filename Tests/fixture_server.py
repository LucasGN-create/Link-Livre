import http.server
import pathlib
import sys
import time
import urllib.parse

root = pathlib.Path(sys.argv[1])
port_file = pathlib.Path(sys.argv[2])


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == "/missing":
            self.send_error(404)
            return
        if path == "/slow-media.mp4":
            data = (root / "media.mp4").read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            try:
                for offset in range(0, len(data), 512):
                    self.wfile.write(data[offset : offset + 512])
                    self.wfile.flush()
                    time.sleep(0.15)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if path == "/slow":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(8 * 1024 * 1024))
            self.send_header("Content-Disposition", 'attachment; filename="slow.bin"')
            self.end_headers()
            try:
                for _ in range(128):
                    self.wfile.write(b"S" * 65536)
                    self.wfile.flush()
                    time.sleep(0.10)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if path == "/page":
            data = b'<!doctype html><title>Teste de video</title><video controls src="/media.mp4"></video>'
            content_type = "text/html"
            disposition = None
        elif path == "/plain-page":
            data = b"<!doctype html><title>Pagina</title><p>Sem arquivo</p>"
            content_type = "text/html"
            disposition = None
        elif path == "/media.mp4":
            data = (root / "media.mp4").read_bytes()
            content_type = "video/mp4"
            disposition = None
        elif path == "/unicode":
            data = "conteúdo de teste\n".encode()
            content_type = "application/octet-stream"
            disposition = "attachment; filename*=UTF-8''" + urllib.parse.quote("Relatório – ação.txt")
        elif path == "/dots":
            data = b"dots\n"
            content_type = "application/octet-stream"
            disposition = 'attachment; filename="..."'
        else:
            data = b"Link Livre fixture\n"
            content_type = "application/octet-stream"
            disposition = 'attachment; filename="arquivo.txt"'
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        if disposition:
            self.send_header("Content-Disposition", disposition)
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
port_file.write_text(str(server.server_port))
server.serve_forever()
