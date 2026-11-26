"""Replay one Claude Code read session step by step against an OpenAI-compatible server, to see whether its prefix
cache keeps up as the context grows.

Why: Ollama MLX missed its prefix cache from ~120K tokens in the window probe (RESULTS-inkling.md, section 12), and
mlx_lm.server cannot run Claude Code itself (no Inkling tool-call parser in PR 2086). Replaying the recorded
conversation with max_tokens=1 sends both servers the same growing prompts, so per-step time shows cache hit (seconds)
or cold prefill (minutes) without depending on the model's own tool calls.

In: transcript (claude -p stream-json), base URL, model id, label, time budget. Out: one JSON line per step on stdout
and in replay-<label>.jsonl: step, prompt_tokens, seconds. Stops at the budget or after a step over --max-step-s.
"""
import argparse, json, time, urllib.request

ap = argparse.ArgumentParser()
ap.add_argument("transcript"); ap.add_argument("--url", required=True); ap.add_argument("--model", required=True)
ap.add_argument("--label", required=True); ap.add_argument("--budget-s", type=int, default=5400)
ap.add_argument("--max-step-s", type=int, default=1200); ap.add_argument("--start", type=int, default=1)
a = ap.parse_args()

SYSTEM = ("You are a coding harness working in a git repository. Use the Read tool to read files. "
          "Follow the user's instructions exactly. ") * 40   # a stable ~1K-token system prefix, like Claude Code's
TOOLS = [{"type": "function", "function": {"name": "Read", "description": "Read a file from the local filesystem.",
          "parameters": {"type": "object", "properties": {"file_path": {"type": "string"}}, "required": ["file_path"]}}}]
USER = ("The files listed in FILES.txt are a project. Read every one of them completely, in order, with the Read tool, "
        "one file per call. Questions about details anywhere in these files come later. When done, reply only: done N")

# Group assistant events into turns by position: a turn is the run of assistant events between two user events
# (thinking and tool_use arrive as separate events; Ollama reuses message ids across turns, so ids cannot group).
turns, order, results, last = {}, [], {}, None
for line in open(a.transcript, encoding="utf-8"):
    try: d = json.loads(line)
    except ValueError: continue
    if d.get("type") == "assistant":
        if last != "assistant": order.append(len(order)); turns[order[-1]] = []
        turns[order[-1]] += [b for b in d["message"]["content"] if b["type"] == "tool_use"]
        last = "assistant"
    elif d.get("type") == "user" and isinstance(d["message"]["content"], list):
        last = "user"
        for b in d["message"]["content"]:
            if b.get("type") == "tool_result":
                c = b["content"]
                results[b["tool_use_id"]] = c if isinstance(c, str) else "".join(x.get("text", "") for x in c)

msgs = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": USER}]
prefixes = []           # prompt before each assistant turn
for mid in order:
    calls = turns[mid]
    if not calls: continue
    prefixes.append(list(msgs))
    msgs.append({"role": "assistant", "content": "", "tool_calls": [
        {"id": c["id"], "type": "function", "function": {"name": c["name"], "arguments": json.dumps(c["input"])}} for c in calls]})
    for c in calls:
        msgs.append({"role": "tool", "tool_call_id": c["id"], "content": results.get(c["id"], "")})
prefixes.append(list(msgs))

out = open(f"replay-{a.label}.jsonl", "a", encoding="utf-8")
t0 = time.time()
for i, p in enumerate(prefixes, 1):
    if i < a.start: continue
    body = {"model": a.model, "messages": p, "tools": TOOLS, "max_tokens": 1, "temperature": 0, "stream": False}
    req = urllib.request.Request(a.url.rstrip("/") + "/v1/chat/completions", json.dumps(body).encode(),
                                 {"content-type": "application/json", "authorization": "Bearer local"})
    s = time.time()
    try:
        r = json.loads(urllib.request.urlopen(req, timeout=a.max_step_s + 600).read())
        row = {"label": a.label, "step": i, "of": len(prefixes), "prompt_tokens": r.get("usage", {}).get("prompt_tokens"),
               "seconds": round(time.time() - s, 1)}
    except Exception as e:
        row = {"label": a.label, "step": i, "of": len(prefixes), "error": str(e)[:200], "seconds": round(time.time() - s, 1)}
    print(json.dumps(row), flush=True); out.write(json.dumps(row) + "\n"); out.flush()
    if "error" in row or row["seconds"] > a.max_step_s or time.time() - t0 > a.budget_s:
        print(json.dumps({"label": a.label, "stopped_at": i, "total_s": round(time.time() - t0)}), flush=True); break
