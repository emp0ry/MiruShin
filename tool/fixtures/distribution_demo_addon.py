"""Loopback-only Stremio fixture. Generates a rights-cleared test pattern."""

import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from urllib.parse import urlsplit


def serve(port: int, video: bytes) -> None:
    media = {"id": "mirushin:demo", "type": "movie", "name": "MiruShin Test Pattern",
             "classification": "general", "description": "A generated 5-second test pattern."}
    mature = {**media, "id": "mirushin:mature", "name": "Mature Test Pattern",
              "classification": "mature",
              "description": "The same harmless test pattern with a fictional mature classification."}
    payloads = {
        "/manifest.json": {
            "id": "org.mirushin.distribution-demo", "version": "1.0.0",
            "name": "MiruShin Distribution Demo", "types": ["movie"],
            "resources": ["catalog", "meta", "stream"],
            "catalogs": [{"type": "movie", "id": "demo", "name": "Test Pattern"}],
        },
        "/catalog/movie/demo.json": {"metas": [
            media,
            mature,
            {"id": "mirushin:unknown", "type": "movie", "name": "Unclassified Fixture"},
            {"id": "mirushin:blocked", "type": "movie", "name": "Restricted Fixture",
             "classification": "explicit"},
        ]},
        "/meta/movie/mirushin:demo.json": {"meta": media},
        "/meta/movie/mirushin:mature.json": {"meta": mature},
        "/stream/movie/mirushin:demo.json": {"streams": [
            {"url": f"http://127.0.0.1:{port}/pattern.mp4", "title": "Generated MP4"},
        ]},
    }
    payloads["/stream/movie/mirushin:mature.json"] = payloads["/stream/movie/mirushin:demo.json"]

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            path = urlsplit(self.path).path.replace("%3A", ":").replace("%3a", ":")
            if path in payloads:
                body = json.dumps(payloads[path]).encode()
                self.reply(200, "application/json", body)
            elif path == "/pattern.mp4":
                bounds = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
                if bounds:
                    start = int(bounds[1])
                    end = min(int(bounds[2]) if bounds[2] else len(video) - 1, len(video) - 1)
                    if start > end:
                        self.send_error(416)
                        return
                    self.reply(206, "video/mp4", video[start:end + 1],
                               f"bytes {start}-{end}/{len(video)}")
                else:
                    self.reply(200, "video/mp4", video)
            else:
                self.send_error(404)

        def reply(self, status, content_type, body, content_range=None):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Cache-Control", "no-store")
            if content_range:
                self.send_header("Content-Range", content_range)
            if content_type == "video/mp4":
                self.send_header("Accept-Ranges", "bytes")
            self.end_headers()
            self.wfile.write(body)

    print(f"Demo manifest http://127.0.0.1:{port}/manifest.json", flush=True)
    with ThreadingHTTPServer(("127.0.0.1", port), Handler) as server:
        server.serve_forever()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8792)
    args = parser.parse_args()
    with TemporaryDirectory() as directory:
        path = Path(directory) / "pattern.mp4"
        subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i",
                        "testsrc2=size=384x216:rate=12", "-t", "5", "-c:v", "libx264",
                        "-movflags", "+faststart", str(path)], check=True)
        try:
            serve(args.port, path.read_bytes())
        except KeyboardInterrupt:
            pass
