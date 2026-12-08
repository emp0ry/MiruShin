# SPDX-License-Identifier: MIT
"""Loopback reference server for the video, comics, and timing protocols."""

import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import struct
from urllib.parse import parse_qs, unquote, urlsplit
import zlib

VIDEO = {"id": "mock:film", "type": "movie", "name": "Synthetic color test"}
COMIC = {
    "id": "mock:comic",
    "type": "manga",
    "name": "Two color pages",
    "readingDirection": "rtl",
    "classification": "general",
}
CHAPTER = "mock:chapter:1"
RELEASE = "org.mirushin.examples:synthetic-v1"
DURATION_MS = 12_000
OPENING = {"type": "opening", "startMs": 1_000, "endMs": 3_000}
ENDING = {"type": "ending", "startMs": 9_000, "endMs": 11_000}


def manifest(service):
    return {
        "id": f"org.mirushin.examples.{service}",
        "name": f"MiruShin mock {service}",
        "version": "1.0.0",
        "description": "Local synthetic content and fixture data.",
        "resources": ["catalog", "meta", "stream"] if service == "video" else ["catalog"],
        "types": ["movie"],
        "catalogs": [{"type": "movie", "id": "mock", "name": "Mock films",
                      "extra": [{"name": "search"}, {"name": "skip"}]}],
        "idPrefixes": ["mock:"],
    }


def semantic_response(service, parts, origin):
    if parts == ["manifest.json"]:
        return manifest(service)
    if parts == ["mirushin", "v1", "capabilities.json"]:
        capability = {"video": "streamDetails", "manga": "reader", "timing": "timing"}[service]
        document = {
            "namespace": "org.mirushin.addon",
            "version": 1,
            "capabilities": {capability: 1},
            "classification": "general",
        }
        if service == "manga":
            document["catalogs"] = [{"type": "manga", "id": "shorts", "name": "Short comics",
                                      "extra": [{"name": "search"}]}]
        return document

    extended = parts[:2] == ["mirushin", "v1"]
    route = parts[2:] if extended else parts
    if len(route) not in (3, 4) or not route[-1].endswith(".json"):
        return None
    resource, media_type, media_id = (unquote(part) for part in route[:3])
    args = parse_qs(route[3][:-5]) if len(route) == 4 else {}
    if len(route) == 3:
        media_id = media_id[:-5]

    video_url = origin + "/video/fixture.mp4"
    if not extended and resource == "catalog" and media_type == "movie" and media_id == "mock":
        search = args.get("search", [""])[0].casefold()
        return {"metas": [VIDEO] if service == "video"
                and search in VIDEO["name"].casefold() and args.get("skip", ["0"]) == ["0"] else []}
    if service == "video" and media_type == "movie" and media_id == VIDEO["id"]:
        if not extended and resource == "meta":
            return {"meta": VIDEO}
        if not extended and resource == "stream":
            return {"streams": [{"url": video_url, "name": "Synthetic MP4",
                                 "subtitles": [{"id": "mock:captions",
                                    "url": origin + "/video/fixture.vtt", "lang": "eng"}]}]}
        if extended and resource == "stream-details":
            return {"streams": [{"url": video_url, "releaseId": RELEASE,
                                 "durationMs": DURATION_MS, "width": 640, "height": 360,
                                 "resolution": "360p", "videoCodec": "h264",
                                 "classification": "general", "segments": [OPENING]}]}
    if not extended:
        return None
    if service == "manga" and media_type == "manga":
        if resource == "catalog" and media_id == "shorts":
            search = args.get("search", [""])[0].casefold()
            return {"metas": [COMIC] if search in COMIC["name"].casefold() else []}
        if resource == "meta" and media_id == COMIC["id"]:
            return {"meta": COMIC}
        if resource == "chapters" and media_id == COMIC["id"]:
            return {"chapters": [{"id": CHAPTER, "name": "Chapter 1", "number": 1,
                                   "classification": "general"}]}
        if resource == "pages" and media_id == CHAPTER:
            return {"chapterId": CHAPTER, "classification": "general", "pages": [
                {"url": f"{origin}/manga/page-{index}.png", "format": "png"}
                for index in (1, 2)
            ]}
    if (service == "timing" and resource == "segments" and media_type == "movie"
            and media_id == VIDEO["id"] and args.get("release") == [RELEASE]):
        return {"videoId": media_id, "releaseId": RELEASE,
                "durationMs": DURATION_MS, "segments": [ENDING]}
    return None


def solid_page(color: bytes) -> bytes:
    def chunk(name, body):
        return (struct.pack(">I", len(body)) + name + body
                + struct.pack(">I", zlib.crc32(name + body)))
    width, height = 420, 600
    return (bytes.fromhex("89504e470d0a1a0a")
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\x00" + color * width) * height))
            + chunk(b"IEND", b""))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass  # Configured paths may contain secrets.

    def _respond(self, status, content_type, content):
        self.send_response(status)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(content)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        service, *parts = urlsplit(self.path).path.lstrip("/").split("/")
        if service not in {"video", "manga", "timing"}:
            return self._respond(404, "application/json", b"{}")
        origin = f"http://127.0.0.1:{self.server.server_port}"
        if service == "video" and parts == ["fixture.mp4"] and self.server.video:
            return self._respond(200, "video/mp4", self.server.video.read_bytes())
        if service == "video" and parts == ["fixture.vtt"]:
            return self._respond(200, "text/vtt", b"WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nSynthetic opening\n")
        if service == "manga" and parts in (["page-1.png"], ["page-2.png"]):
            color = bytes.fromhex("125A63" if parts[0] == "page-1.png" else "FFD396")
            return self._respond(200, "image/png", solid_page(color))
        data = semantic_response(service, parts, origin)
        self._respond(404 if data is None else 200, "application/json",
                      json.dumps(data or {}).encode("utf-8"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", default=8787, type=int)
    parser.add_argument("--video", type=Path)
    config = parser.parse_args()
    if config.video and (not config.video.is_file() or config.video.stat().st_size > 16 * 1024 * 1024):
        parser.error("Use a fixture MP4 smaller than 16 MiB.")
    with ThreadingHTTPServer(("127.0.0.1", config.port), Handler) as server:
        server.video = config.video
        print(f"MiruShin addon examples on http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
