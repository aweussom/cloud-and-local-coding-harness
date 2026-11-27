"""Pass-through HTTP proxy that records every request body a harness sends to an OpenAI-compatible server.

Why: prefix caching reuses an identical token prefix and nothing else, so the question "how much of the next prompt
can the server reuse" is answered by the request bodies themselves, in the order the server sees them. Ollama does
not log bodies, and reading the harness source says what it intends, not what it sends. One proxy per upstream
(one per card) keeps the order each server saw.

    python trace-proxy.py --listen 18101 --upstream http://<host>:11434 --label main --out results/trace/run1.jsonl

In: listen port, upstream base URL, a label for the seat (main, sub), the JSONL to append to. Out: one row per POST:
label, n (order on this proxy), path, the parsed body, seconds to first body byte, total seconds, and the usage
object when the upstream sent one. Analyze with trace-prefix.py. The response is forwarded unchanged, streamed.
"""
import argparse, http.client, json, re, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--listen", type=int, required=True); ap.add_argument("--upstream", required=True)
ap.add_argument("--label", required=True); ap.add_argument("--out", required=True)
a = ap.parse_args()

upstream = urllib.parse.urlsplit(a.upstream)
out = open(a.out, "a", encoding="utf-8")
lock = threading.Lock()
counter = [0]
# Hop-by-hop headers are the proxy's own business in both directions; the body goes back close-delimited.
SKIP = {"host", "connection", "content-length", "transfer-encoding", "keep-alive", "accept-encoding"}


class Proxy(BaseHTTPRequestHandler):
    """One request in, the same request to the upstream, the upstream's bytes back as they arrive."""

    def forward(self, body):
        """Send this request upstream and stream the response back.

        Why streamed chunk by chunk: the harness has per-chunk timeouts and the server sends SSE keep-alives during
        a long prefill; buffering the response would turn a slow prefill into a client timeout.
        In: the request body bytes or None. Out: (seconds to first body byte, last 4000 bytes of the response),
        the tail being where a streamed `usage` object sits.
        """
        conn = http.client.HTTPConnection(upstream.hostname, upstream.port or 80, timeout=3600)
        headers = {k: v for k, v in self.headers.items() if k.lower() not in SKIP}
        started = time.time()
        conn.request(self.command, self.path, body=body, headers=headers)
        resp = conn.getresponse()
        self.send_response(resp.status)
        for k, v in resp.getheaders():
            if k.lower() not in SKIP: self.send_header(k, v)
        self.send_header("Connection", "close")
        self.end_headers()
        first, tail = None, b""
        while True:
            chunk = resp.read1(65536)
            if not chunk: break
            if first is None: first = time.time() - started
            self.wfile.write(chunk); self.wfile.flush()
            tail = (tail + chunk)[-4000:]
        conn.close()
        return first, tail

    def do_GET(self):
        """Forward a GET (model listings) without recording it. In: the request. Out: the upstream's response."""
        self.forward(None)

    def do_POST(self):
        """Forward a POST and append one row describing it.

        Why the row is written after the response: time to first byte and usage are only known then; the order
        number is taken before forwarding, so rows sort by arrival even when two requests overlap.
        In: the request. Out: the upstream's response to the client, one JSON line in the trace file.
        """
        raw = self.rfile.read(int(self.headers.get("content-length", 0)))
        with lock:
            counter[0] += 1
            n = counter[0]
        started = time.time()
        first, tail = self.forward(raw)
        try: body = json.loads(raw)
        except ValueError: body = {"unparsed": raw.decode("utf-8", "replace")[:2000]}
        usages = re.findall(rb'"usage"\s*:\s*(\{(?:[^{}]|\{[^{}]*\})*\})', tail)
        row = {"label": a.label, "n": n, "at": round(started, 3), "path": self.path, "ttfb_s": first and round(first, 2),
               "total_s": round(time.time() - started, 2), "usage": json.loads(usages[-1]) if usages else None,
               "body": body}
        with lock:
            out.write(json.dumps(row) + "\n"); out.flush()
        print(f"{a.label} #{n} {self.path} ttfb={row['ttfb_s']}s total={row['total_s']}s usage={row['usage']}", flush=True)

    def log_message(self, *args):
        """Silence the default per-request stderr line; do_POST prints its own. In: ignored. Out: nothing."""


print(f"trace-proxy {a.label}: :{a.listen} -> {a.upstream}, writing {a.out}", flush=True)
ThreadingHTTPServer(("127.0.0.1", a.listen), Proxy).serve_forever()
