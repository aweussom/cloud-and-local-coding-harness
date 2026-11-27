"""Reduce a trace-proxy.py trace to what a prefix cache could reuse, request by request.

Why: a prefix cache reuses the longest identical prefix and recomputes everything after the first difference. Two
numbers per request say what the harness costs: the prefix shared with the PREVIOUS request on the same server (what
a one-slot cache such as Ollama with OLLAMA_NUM_PARALLEL=1 can reuse) and the prefix shared with the BEST earlier
request (what a cache that keeps several prefixes could reuse). The gap between them is what interleaved agents cost.
Where the prefix breaks names the block to fix in the harness.

    python trace-prefix.py results/trace/run1.jsonl [--label main] [--show-breaks]

In: the trace. Out: one line per chat request and a summary per label. Sizes are characters of the serialized
prompt, not tokens: the request order is system messages, tool schemas, then the conversation, which is where a
Qwen-style chat template puts them [INFERRED, not the server's own rendering]; `cached` is the server's count when
its usage object carries one.
"""
import argparse, hashlib, json

ap = argparse.ArgumentParser()
ap.add_argument("trace"); ap.add_argument("--label"); ap.add_argument("--show-breaks", action="store_true")
a = ap.parse_args()


def blocks_of(body):
    """Split one chat request into the blocks a template renders, in prompt order.

    Why blocks and not one string: the first block that differs is the finding (a tool schema, the system prompt,
    a rewritten assistant turn), and a character offset alone does not name it.
    In: the request body. Out: a list of (kind, text); kind is system, tools, or the message role.
    """
    msgs = body.get("messages", [])
    head = [m for m in msgs if m.get("role") == "system"]
    rest = [m for m in msgs if m.get("role") != "system"]
    out = [("system", json.dumps(m.get("content"), ensure_ascii=False)) for m in head]
    out += [("tools:" + t.get("function", {}).get("name", "?"), json.dumps(t, ensure_ascii=False)) for t in body.get("tools") or []]
    for m in rest:
        kept = {k: v for k, v in m.items() if k != "role"}
        out.append((m.get("role", "?"), json.dumps(kept, ensure_ascii=False)))
    return out


def shared(x, y):
    """Length of the common prefix of two block lists.

    In: two lists from blocks_of. Out: (characters shared, index of the first block that differs); a block that
    differs part-way contributes its own common prefix, because a cache reuses tokens, not messages.
    """
    chars = 0
    for i, (p, q) in enumerate(zip(x, y)):
        if p == q: chars += len(p[1]); continue
        same = 0
        if p[0] == q[0]:
            limit = min(len(p[1]), len(q[1]))
            while same < limit and p[1][same] == q[1][same]: same += 1
        return chars + same, i
    return chars, min(len(x), len(y))


def cached_of(usage):
    """Pull the server's cached-token count out of a usage object. In: usage or None. Out: the count or None.
    OpenAI puts it under prompt_tokens_details.cached_tokens; a server that reports none gives None, not 0."""
    details = (usage or {}).get("prompt_tokens_details") or {}
    return details.get("cached_tokens")


rows = [json.loads(line) for line in open(a.trace, encoding="utf-8")]
rows = [r for r in rows if "messages" in r["body"] and (not a.label or r["label"] == a.label)]
rows.sort(key=lambda r: r["at"])

seen = {}       # label -> block lists of earlier requests, in arrival order
totals = {}     # label -> [requests, chars, shared with previous, shared with best earlier]
print(f"{'label':6} {'n':>3} {'agent':8} {'msgs':>4} {'chars':>8} {'prev%':>6} {'best%':>6} {'new':>8} {'ttfb':>7} {'prompt':>7} {'cached':>7}  breaks at")
for r in rows:
    blocks = blocks_of(r["body"])
    size = sum(len(text) for _, text in blocks)
    # An agent is its system prompt: main, explore and title each send their own, so the hash tells the seats apart.
    agent = hashlib.sha1("".join(t for k, t in blocks if k == "system").encode()).hexdigest()[:8]
    earlier = seen.setdefault(r["label"], [])
    prev, at = shared(blocks, earlier[-1]) if earlier else (0, 0)
    best = max((shared(blocks, e)[0] for e in earlier), default=0)
    # Nothing of the previous request was changed when the difference starts where the previous request ended.
    extends = bool(earlier) and at == len(earlier[-1])
    where = "extends previous" if extends else f"{at}:{blocks[at][0]}" if at < len(blocks) else "shorter than previous"
    usage = r.get("usage") or {}
    print(f"{r['label']:6} {r['n']:>3} {agent:8} {len(r['body']['messages']):>4} {size:>8} {100 * prev / size:>5.0f}% "
          f"{100 * best / size:>5.0f}% {size - best:>8} {r['ttfb_s'] or 0:>7} {usage.get('prompt_tokens') or '-':>7} "
          f"{cached_of(usage) if cached_of(usage) is not None else '-':>7}  {where}")
    if a.show_breaks and earlier and at < min(len(blocks), len(earlier[-1])) and blocks[at][0] == earlier[-1][at][0]:
        cut = shared([blocks[at]], [earlier[-1][at]])[0]
        print(f"         was: ...{earlier[-1][at][1][max(0, cut - 60):cut + 120]!r}")
        print(f"         now: ...{blocks[at][1][max(0, cut - 60):cut + 120]!r}")
    earlier.append(blocks)
    t = totals.setdefault(r["label"], [0, 0, 0, 0])
    t[0] += 1; t[1] += size; t[2] += prev; t[3] += best

print()
for label, (count, size, prev, best) in totals.items():
    print(f"{label}: {count} requests, {size} chars sent; reusable vs previous request {100 * prev / size:.0f}%, "
          f"vs best earlier request {100 * best / size:.0f}%")
