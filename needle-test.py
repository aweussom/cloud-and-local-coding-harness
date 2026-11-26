"""Long-context recall: hide one fact in a large real-text haystack, with a look-alike decoy, and check the answer.

Why: a long-context claim (a model card's "512K", a KV quantization, a raised --context-length) is only worth
something if the model can still find a specific fact at that length. bench-speed.py's haystack is repeated filler
and catches garbled output, not weak recall. Here the haystack is real code and docs (NoLlama's own files by
default), the needle is a random code the model cannot know, and a decoy with a near-identical sentence and a
similar code sits elsewhere, so "found a code" and "found the right code" are different results.

    python needle-test.py --url http://<5090>:30000/v1 --model thinkingmachines/Inkling-2-Mini --label inkling-131k --lengths 64000,120000
    python needle-test.py --url http://<5090>:11434 --ollama-num-ctx 262144 --model qwen3.8:27b --label qwen --lengths 64000,128000,256000

In: endpoint (OpenAI …/v1, or an Ollama base URL with --ollama-num-ctx, which uses /api/chat so the context can be
set per request), model, target lengths in tokens, needle depths. Out: one line per run and a JSON row per run in
results/needle-<label>.jsonl with the server's prompt token count, the expected code, the answer, and a verdict:
PASS (right code, no decoy), DECOY (gave the decoy's code), MISS (neither), NO_ANSWER (thinking used the whole
output budget, so recall was not tested), ERROR (request failed, message kept).
"""
import argparse
import glob
import json
import os
import random
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
QUESTION = ("\n\n---\nSomewhere in the text above there is a depot note giving the gate code for the Tromsø depot. "
            "What is the gate code for the Tromsø depot? Reply with the code only.")


def load_corpus(root):
    """Concatenate a repo's text files into one string to cut haystacks from.

    Why real files: repeated filler is trivially compressible and tells nothing about recall in the text a coding
    harness actually feeds a model. In: repo root. Out: the text, files in sorted path order (stable across runs),
    venvs, .git, node_modules, JSON and files over 400 KB (data dumps, not text a harness reads) skipped.
    """
    parts = []
    for ext in ("py", "md", "ps1", "js", "html", "css"):
        for p in sorted(glob.glob(os.path.join(root, "**", f"*.{ext}"), recursive=True)):
            if any(s in p for s in ("venv", ".git", "node_modules", "site-packages")) or os.path.getsize(p) > 400_000:
                continue
            try:
                with open(p, encoding="utf-8") as f:
                    parts.append(f"\n\n===== {os.path.relpath(p, root)} =====\n" + f.read())
            except (UnicodeDecodeError, OSError):
                continue
    return "".join(parts)


def make_codes(rng):
    """A needle code and a decoy code that differ in two swapped digits and the word.

    In: seeded Random. Out: (code, decoy). The decoy shares the format so a model that matches on shape alone fails.
    """
    words = ["HERON", "KESTREL", "PLOVER", "OSPREY", "MERLIN", "CURLEW", "GANNET", "SISKIN"]
    d = [rng.randint(0, 9) for _ in range(4)]
    while d[1] == d[2]:
        d[2] = rng.randint(0, 9)
    w1, w2 = rng.sample(words, 2)
    return "".join(map(str, d)) + "-" + w1, "".join(map(str, [d[0], d[2], d[1], d[3]])) + "-" + w2


def build(corpus, n_chars, depth, code, decoy, rng):
    """Cut a haystack of n_chars and insert the needle at `depth` and the decoy at a different depth.

    Why insert at a line break: a sentence spliced into the middle of a token run is easier to spot than a line
    among lines. The cut start is random so runs at one length do not share a prefix (no prefix-cache effects).
    In: corpus, length in chars, depth 0..1, codes, Random. Out: the prompt.
    """
    start = rng.randint(0, max(0, len(corpus) - n_chars))
    hay = corpus[start:start + n_chars]
    if len(hay) < n_chars:
        hay = (hay + corpus)[:n_chars]
    needle = f"\n# Depot note: the gate code for the Tromsø depot is {code}.\n"
    decoy_s = f"\n# Depot note: the gate code for the Trondheim depot is {decoy}.\n"
    decoy_depth = (depth + 0.4) % 1.0
    for pos_frac, text in sorted([(depth, needle), (decoy_depth, decoy_s)], reverse=True):
        pos = int(len(hay) * pos_frac)
        nl = hay.find("\n", pos)
        pos = nl if nl != -1 else pos
        hay = hay[:pos] + text + hay[pos:]
    return hay + QUESTION


def ask(a, prompt):
    """Send one prompt and return (answer text, thinking text, prompt tokens, seconds, error).

    In: parsed args, prompt. Out: the tuple; error is None on success. Ollama's /api/chat is used when
    --ollama-num-ctx is set, because its OpenAI endpoint takes the context only from the server's environment.
    """
    if a.ollama_num_ctx:
        url = a.url.rstrip("/") + "/api/chat"
        body = {"model": a.model, "stream": False, "messages": [{"role": "user", "content": prompt}],
                "options": {"num_ctx": a.ollama_num_ctx, "temperature": 0, "num_predict": a.max_tokens}}
    else:
        url = a.url.rstrip("/") + "/chat/completions"
        body = {"model": a.model, "messages": [{"role": "user", "content": prompt}], "temperature": 0,
                "max_tokens": a.max_tokens}
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=3600) as resp:
            r = json.loads(resp.read())
    except urllib.error.HTTPError as e:
        return "", "", None, round(time.time() - t0, 1), f"HTTP {e.code}: {e.read()[:300]!r}"
    except Exception as e:  # noqa: BLE001 - a timeout or reset is a result to record, not a crash
        return "", "", None, round(time.time() - t0, 1), repr(e)[:300]
    secs = round(time.time() - t0, 1)
    if a.ollama_num_ctx:
        m = r.get("message") or {}
        return m.get("content") or "", m.get("thinking") or "", r.get("prompt_eval_count"), secs, None
    m = (r.get("choices") or [{}])[0].get("message") or {}
    think = m.get("reasoning_content") or m.get("reasoning") or ""
    return m.get("content") or "", think, (r.get("usage") or {}).get("prompt_tokens"), secs, None


def main():
    """Calibrate chars per token on this model's tokenizer, then run every length x depth and write rows."""
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--model", required=True)
    ap.add_argument("--label", required=True)
    ap.add_argument("--lengths", default="64000,128000")
    ap.add_argument("--depths", default="0.1,0.5,0.9")
    ap.add_argument("--corpus", default=os.path.join(HERE, "..", "NoLlama"))
    ap.add_argument("--ollama-num-ctx", type=int, default=0)
    ap.add_argument("--max-tokens", type=int, default=16384)
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    corpus = load_corpus(a.corpus)
    rng = random.Random(a.seed)
    # Calibration: the tokenizers differ, and code tokenizes denser than prose, so a fixed chars/4 would miss the
    # target length by a lot. One small request gives this model's own ratio.
    # Three random 30K-char samples, since the corpus mixes prose and code of different density.
    chars = toks = 0
    err = None
    for _ in range(3):
        st = rng.randint(0, len(corpus) - 30000)
        sample = corpus[st:st + 30000]
        _, _, pt, _, err = ask(argparse.Namespace(**{**vars(a), "max_tokens": 1}), sample)
        if pt:
            chars, toks = chars + len(sample), toks + pt
    pt = toks
    cpt = chars / toks if toks else 3.3
    print(f"corpus {len(corpus):,} chars; {cpt:.2f} chars/token ({'measured' if pt else 'assumed, ' + str(err)})")
    out_path = os.path.join(HERE, "results", f"needle-{a.label}.jsonl")
    stamp = time.strftime("%Y%m%d-%H%M%S")
    for n in [int(x) for x in a.lengths.split(",")]:
        for depth in [float(x) for x in a.depths.split(",")]:
            code, decoy = make_codes(rng)
            prompt = build(corpus, int(n * cpt), depth, code, decoy, rng)
            ans, think, pt, secs, err = ask(a, prompt)
            if err:
                verdict = "ERROR"
            elif code in ans and decoy not in ans:
                verdict = "PASS"
            elif not ans.strip() and len(think) > 0:
                verdict = "NO_ANSWER"  # thinking used the whole output budget; not a recall miss
            elif decoy in ans:
                verdict = "DECOY"
            else:
                verdict = "MISS"
            row = {"when": stamp, "label": a.label, "model": a.model, "target_tokens": n, "prompt_tokens": pt,
                   "depth": depth, "code": code, "decoy": decoy, "verdict": verdict, "answer": ans[:500],
                   "thinking_chars": len(think), "thinking_tail": think[-600:], "seconds": secs, "error": err}
            print(f"  {a.label:14} {n // 1000:>4}k depth {depth:.1f}: {verdict:6} prompt={pt} {secs}s "
                  f"think={len(think)} answer={ans.strip()[:60]!r}{' ' + err if err else ''}", flush=True)
            with open(out_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
