#!/usr/bin/env python3
"""로컬 확인용 정적 서버.

파이썬 기본 http.server는 Range 요청을 처리하지 못해 Safari에서 오디오가 재생되지 않는다.
이 서버는 Range 요청에 206으로 답한다.

    python3 scripts/serve.py            # http://localhost:8000 (이 Mac에서만 열림)
    python3 scripts/serve.py --lan      # 같은 Wi-Fi의 아이폰에서도 열림 (http://<Mac 주소>:8000)
"""
import argparse
import os
import re
from functools import partial
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Handler(SimpleHTTPRequestHandler):
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map, ".webmanifest": "application/manifest+json"}
    _remaining = None

    def send_head(self):
        self._remaining = None
        path = self.translate_path(self.path)
        match = re.fullmatch(r"bytes=(\d*)-(\d*)", (self.headers.get("Range") or "").strip())
        if not match or not os.path.isfile(path) or match.groups() == ("", ""):
            return super().send_head()

        size = os.path.getsize(path)
        first, last = match.groups()
        if first == "":  # bytes=-N : 끝에서 N바이트
            start, end = max(0, size - int(last)), size - 1
        else:
            start = int(first)
            end = min(int(last), size - 1) if last else size - 1
        if start >= size or start > end:
            self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
            self.send_header("Content-Range", f"bytes */{size}")
            self.end_headers()
            return None

        handle = open(path, "rb")
        handle.seek(start)
        self._remaining = end - start + 1
        self.send_response(HTTPStatus.PARTIAL_CONTENT)
        self.send_header("Content-Type", self.guess_type(path))
        self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Length", str(self._remaining))
        self.end_headers()
        return handle

    def copyfile(self, source, outputfile):
        if self._remaining is None:
            return super().copyfile(source, outputfile)
        remaining, self._remaining = self._remaining, None
        while remaining > 0:
            chunk = source.read(min(64 * 1024, remaining))
            if not chunk:
                break
            outputfile.write(chunk)
            remaining -= len(chunk)

    def end_headers(self):
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


def main():
    parser = argparse.ArgumentParser(description="Audio Hooks 로컬 확인용 서버")
    parser.add_argument("--port", type=int, default=8000)
    parser.add_argument("--lan", action="store_true", help="같은 네트워크의 다른 기기에서도 열 수 있게 한다")
    args = parser.parse_args()
    host = "0.0.0.0" if args.lan else "127.0.0.1"
    server = ThreadingHTTPServer((host, args.port), partial(Handler, directory=ROOT))
    print(f"{ROOT} 를 http://{'<이 Mac의 주소>' if args.lan else 'localhost'}:{args.port} 에서 제공합니다. 끝내려면 Ctrl+C.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
