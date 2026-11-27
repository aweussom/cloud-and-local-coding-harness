"""Time the prefill of recorded requests, cold and as a growing chain, against one OpenAI-compatible server.

Why: on the B60 a subagent request that added one 60K-character file read waited 41 s for its first token, and the
next request, adding a second read of the same size, waited 76 s [OBSERVED 2026-11-27, night-B-coder-b60-cap12k].
Either prefill gets slower deeper into the context, or the first read was not reused from the prefix cache. The
server reports no cached-token count, so this measures it: the cost of the second read is (cold whole prompt) minus
(cold prompt without it) if depth is the cause, and the chain should then match that difference.

    python replay-prefill.py --trace results/trace/night-B-coder-b60-cap12k.jsonl --rows 40,41,42 --url http://127.0.0.1:8000

In: a trace-proxy.py trace, the 0-based positions (among --label rows, by arrival) of consecutive requests of one
session, shortest first, and the server URL. Out: one line per request sent, with the prompt size in characters and
the seconds until the reply; max_tokens is 1 and nothing streams, so the time is prefill plus one token.
Order: every row cold (a nonce in front of the system prompt, so nothing can match), then the rows as recorded
(each extends the one before), then the last row again (everything should match).
"""
import argparse, json, time, urllib.request, uuid

ap = argparse.ArgumentParser()
ap.add_argument("--trace", required=True); ap.add_argument("--rows", required=True)
ap.add_argument("--url", required=True); ap.add_argument("--label", default="sub")
a = ap.parse_args()

rows = [json.loads(line) for line in open(a.trace, encoding="utf-8")]
rows = sorted((r for r in rows if r["label"] == a.label and "messages" in r["body"]), key=lambda r: r["at"])
picked = [rows[int(i)]["body"] for i in a.rows.split(",")]


def send(body, nonce):
    """Send one recorded request with max_tokens=1 and time it.

    Why a nonce in the first message: a prefix cache matches from the first token, so one changed word at the start
    makes the whole prompt new, which is the cold case. In: the recorded body, and whether to make it cold.
    Out: (characters of message content, seconds until the full reply). Raises on an HTTP error.
    """
    body = json.loads(json.dumps(body))
    body["max_tokens"] = 1; body["stream"] = False; body.pop("stream_options", None)
    if nonce:
        body["messages"][0]["content"] = f"[{uuid.uuid4().hex}] " + str(body["messages"][0]["content"])
    size = sum(len(str(m.get("content") or "")) for m in body["messages"])
    req = urllib.request.Request(a.url.rstrip("/") + "/v1/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    started = time.time()
    urllib.request.urlopen(req, timeout=3600).read()
    return size, round(time.time() - started, 1)


for name, body in zip(a.rows.split(","), picked):
    print(f"cold   row {name}: {'%d chars, %s s' % send(body, True)}", flush=True)
for name, body in zip(a.rows.split(","), picked):
    print(f"chain  row {name}: {'%d chars, %s s' % send(body, False)}", flush=True)
print(f"repeat row {a.rows.split(',')[-1]}: {'%d chars, %s s' % send(picked[-1], False)}", flush=True)
