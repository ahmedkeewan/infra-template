"""Smallest app that exercises the whole stack: an API, a worker and a migration.

POST /items stores a row in Postgres; the worker indexes it into Qdrant.
Replace it with your own image.
"""
import json
import os
import signal
import sys
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg

QDRANT = os.environ["QDRANT_URL"]


def db():
    return psycopg.connect(os.environ["DATABASE_URL"], autocommit=True)


def qdrant(method, path, body=None):
    req = urllib.request.Request(QDRANT + path, method=method,
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as res:
        return json.load(res)


def migrate():
    with db() as c:
        c.execute("create table if not exists items ("
                  "id bigserial primary key, name text not null, indexed boolean not null default false)")
    # Qdrant has no healthcheck, so it may still be starting.
    for attempt in range(30):
        try:
            qdrant("GET", "/collections/items")
            return
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            qdrant("PUT", "/collections/items", {"vectors": {"size": 4, "distance": "Cosine"}})
            return
        except urllib.error.URLError:
            if attempt == 29:
                raise
            time.sleep(1)


def vector(name):
    # A stand-in for a real embedding.
    return [1.0, len(name), sum(map(ord, name)) % 97, name.count(" ")]


def worker():
    with db() as c:
        while True:
            rows = c.execute("select id, name from items where not indexed order by id limit 100").fetchall()
            for item_id, name in rows:
                qdrant("PUT", "/collections/items/points?wait=true",
                       {"points": [{"id": item_id, "vector": vector(name), "payload": {"name": name}}]})
                c.execute("update items set indexed = true where id = %s", (item_id,))
            if not rows:
                time.sleep(2)


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            with db() as c:
                c.execute("select 1")
            qdrant("GET", "/collections/items")
            return self.reply(200, {"ok": True})
        if self.path == "/items":
            with db() as c:
                rows = c.execute("select id, name, indexed from items order by id desc limit 50").fetchall()
            return self.reply(200, [{"id": i, "name": n, "indexed": x} for i, n, x in rows])
        self.reply(404, {"error": "not found"})

    def do_POST(self):
        # The sample API has no authentication: keep it behind Access or replace it.
        if self.path != "/items":
            return self.reply(404, {"error": "not found"})
        try:
            size = int(self.headers.get("Content-Length", 0))
            name = json.loads(self.rfile.read(size))["name"] if 0 < size <= 10_000 else None
        except (ValueError, KeyError, TypeError):
            name = None
        if not isinstance(name, str) or not name.strip():
            return self.reply(400, {"error": 'send {"name": "..."}'})
        with db() as c:
            item_id = c.execute("insert into items (name) values (%s) returning id", (name,)).fetchone()[0]
        self.reply(201, {"id": item_id})


def api():
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    {"api": api, "worker": worker, "migrate": migrate}[sys.argv[1]]()
