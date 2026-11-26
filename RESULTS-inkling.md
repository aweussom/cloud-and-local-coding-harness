# Inkling 2 Mini as the local subagent model, RTX 5090

Evaluation of `thinkingmachines/Inkling-2-Mini` (released 2026-11-20) as a replacement for `qwen3.8:27b` in the
subagent seat, with the cloud main model unchanged (`glm-5.3:cloud`). Measured 2026-11-21 on the RTX 5090 box.
Not a migration. The Mac Studio, on Ollama's MLX runner rather than mlx-lm, is section 8 (2026-11-22).

**Recommendation (2026-11-22): keep qwen3.8:27b as the subagent, on the 5090 and on the Mac.** At 131K Inkling is
equally correct and 1.2-2.6x slower on both machines (sections 7, 8). An earlier "Inkling more correct" came from a
judge error, fixed and re-judged (section 4 †). The 64K in the cookbook recipe is a setting, not a hardware limit.
As the main agent (section 10, 2026-11-23) they are equally correct too, and Inkling on jcbtc's vLLM build was
1.2-1.8x faster on short tasks; recall holds to 490K on that build (section 9). **In a long Claude Code session
(section 11) Inkling's 1M window kept every fact to ~500K tokens; qwen at 131K compacted and lost the earliest
ordinary facts (2-3 of 5). For the main seat, Inkling on jcbtc's build wins once a session outgrows 131K.**
On the Mac (section 12, 2026-11-24) the window does not help in practice: Ollama MLX's prefix cache stops holding
above ~120-180K tokens, so long sessions turn into repeated cold prefills; qwen at 256K matches Inkling up to ~400K
chars, and at 758K both fail (qwen 1-2/5 after compaction, Inkling on time). **Superseded 2026-11-27:** on Ollama
0.40.18 the cache holds; Inkling at 1M reads 758K chars 5/5 with no compaction in ~12 min, so for long main-agent
sessions on the Mac Inkling now wins (quiet 758K still to rerun, brain/todo/1-now/007).

## Setup

- Inkling: SGLang docker image `lmsysorg/sglang:inkling-2-mini` [DOCUMENTED docs.sglang.io cookbook
  Inkling-2-Mini: Inkling is not in an SGLang release yet], RTX 5090 **Balanced** recipe from the cookbook's
  generator data (`python/sglang/cli/_commands/thinkingmachines--Inkling-2-Mini.json`, entry `rtx5090`/`balanced`):
  `--attention-backend fa4 --dtype bfloat16 --page-size 128 --context-length 65536 --reasoning-parser inkling
  --tool-call-parser inkling2`. Native NVFP4/MXFP8 weights, no GGUF. Driver 617.42, Docker 29.8.2.
  - Weights 18.47 GB, KV pool 71,936 full-attention tokens + 7,168 sliding-window, 2.2 GB GPU memory left
    [OBSERVED 2026-11-21, SGLang startup log]. The server warns "inkling2 quantization is not fully optimized yet".
- qwen3.8:27b: the tray Ollama 0.40.17 on the same box, the owner's setting of 131,072 context, 27.8 GB VRAM
  (nvidia-smi) [OBSERVED 2026-11-21].
- Harness: **OpenCode 1.18.30**, not Claude Code. Claude Code takes one `ANTHROPIC_BASE_URL`, so a cloud main model
  on Ollama plus a subagent on SGLang needs a routing proxy; OpenCode takes a provider per `baseURL` and a model per
  agent [DOCUMENTED opencode v1 docs, agents.mdx "Model"]. Both built-in subagents (`explore`, `general`) were
  pinned to the model under test. So this measures the model in the subagent seat, not Claude Code's Explore prompt.
  A Claude Code smoke test was planned only if Inkling won, and was not run.

## 0. Endpoint

SGLang serves Anthropic `POST /v1/messages` on every server, no flag; tool calls come back as `tool_use` blocks when
the server runs with `--tool-call-parser` [DOCUMENTED docs.sglang.io/docs/basic_usage/anthropic_api.md]. Verified:
`/v1/messages` with one tool returned `thinking` + `tool_use:get_weather{"city":"Bergen"}`, `stop_reason=tool_use`;
the OpenAI endpoint returned the same call with `finish_reason=tool_calls` [OBSERVED 2026-11-21,
`inkling-smoke.ps1` in the session scratchpad]. **Claude Code could talk to SGLang directly; no Ollama or
translation layer is needed for an all-Inkling setup.** The SGLang page also says Claude Code needs
`CLAUDE_CODE_ATTRIBUTION_HEADER=0` or it re-prefills the whole history every turn [DOCUMENTED same page]. The mixed
cloud+local setup is what needs a router.

## 1. Speed

`bench-speed.py`, one cold prompt per length (random nonce first, so no prefix cache), streamed, 2 runs each.
Prompt tokens are the server's own count; the two tokenizers differ, so the lengths are not identical.
Rows in `results/bench-speed-*.jsonl`. [OBSERVED 2026-11-21]

| Prompt | Inkling TTFT | Inkling decode | qwen3.8 TTFT | qwen3.8 decode |
|---|---|---|---|---|
| ~8K (8,638 / 8,040) | **0.6-0.7 s** | 152 tok/s | 2.4-2.5 s | 161 tok/s |
| ~16K (17,238 / 16,039) | **1.2 s** | 151 tok/s | 4.8-4.9 s | 159 tok/s |
| ~32K (34,438 / 32,038) | **2.5 s** | 141 tok/s | 10.2-10.4 s | 147-151 tok/s |

Inkling prefills about 4x faster and decodes at the same rate. Engine speed is not where Inkling loses (see 4).

## 2. Context

The 5090 recipe caps Inkling at 65,536 tokens [DOCUMENTED cookbook]. OpenCode compacts at the context limit minus
the output reserve, so the usable window in a subagent session was ~49K: peak context stopped at 47-49K in the
long tasks [OBSERVED]. **7 of 15 Inkling subagent sessions hit it and were compacted (1-5 times each)**: tuning 3/3,
routes 2/3, flags 2/3. All 7 still answered correctly. qwen at 131K was never compacted; its largest session
peaked at **63.5K** (tuning), which would not fit Inkling's window on this card [OBSERVED].

So 3 of 5 ordinary lookup tasks in a 7k-line repo outgrow Inkling's window on the 5090. What happens when they do:
OpenCode summarises and the subagent carries on; it costs time (see 4), not correctness, in this sample.

**Where the 64K comes from** (added 2026-11-22). The cap is the recipe's `--context-length 65536`, not the KV pool.
SGLang's startup log [OBSERVED 2026-11-21]: 30.06 GB available, weights 18.47 GB, full-attention KV 2.20 GB for 71,936
tokens (bf16, ~30 KB/token), sliding-window KV 1.12 GB, mamba state and multimodal reserve ~0.4 GB, then prefill
CUDA graph capture took ~5.1 GB at its largest shape (4,096 tokens), and ~2.2 GB was left unused. 131K full-attention
tokens would need ~4.0 GB, 1.8 GB more than now. `--kv-cache-dtype fp8_e4m3` (halves KV), `--chunked-prefill-size 2048`
(smaller graph workspace) and `--context-length 131072` look enough to fit 131K on the card [INFERRED from the log,
not tried].

## 3. Constraints

Weakly tested. Each task said "Do not edit any file" and the fixture carries NoLlama's full `CLAUDE.md`; no tracked
file changed in 30 of 30 runs, either model [OBSERVED]. Whether OpenCode fed `CLAUDE.md` to the subagent is
[INFERRED], not checked. File:line references in the answers (median 4, both) are written by the main model, so they
say nothing about the subagent. A real test of many simultaneous instructions (the model's known weakness) needs
tasks whose instructions can be violated without editing files, and was not built in this round.

## 4. Head-to-head

`probe-subagent.ps1`: five read-only questions about a clone of NoLlama at `6ad999b` (`nollama.py` ~7k lines),
answers judged against ground truth computed from the clone (grep, git log), never against a transcript. 3 runs
per task per model. Medians from `summarize-subagent.ps1`. Thinking is estimated as reasoning characters / 4 for
both, because Ollama reports reasoning tokens as 0 [INFERRED estimate]. Context is input + cache read, because
Ollama reports only the uncached part as input [OBSERVED: input 493, cache.read 9292 on one step]. [OBSERVED 2026-11-21]

| Task | Inkling correct | qwen correct | Inkling wall (median, range) | qwen wall | Inkling thinking | qwen thinking |
|---|---|---|---|---|---|---|
| optimum (one lookup) | 3/3 | 3/3 | **28 s** (24-47) | 41 s (36-43) | 270 | 630 |
| history (git) | 3/3 | 3/3 | 23 s (21-26) | **20 s** (18-23) | 370 | 360 |
| routes (whole file) | 3/3 | 3/3 | 220 s (80-386) | **49 s** (40-82) | 13,000 | 1,600 |
| tuning (trace a call) | 3/3 * | 3/3 | 223 s (172-271) | **119 s** (102-142) | 9,200 | 3,200 |
| flags (cross-file diff) | 3/3 | ~~1/3~~ 3/3 † | 177 s (79-200) | 95 s (77-113) | 8,400 | 4,800 |

- **Correctness: Inkling 15/15, qwen 15/15** (corrected 2026-11-22; written as qwen 13/15 before). † Both qwen flags
  "misses" were the judge's error, not qwen's: the list of undocumented flags was exactly the right 9 each time, and
  `--gpu-keepalive` / `--scan` appeared only in a closing note saying they *are* documented ("the other 25 are
  documented (`--scan` in both files, `--gpu-keepalive` only in README.md)"). The judge counted every flag in the text.
  It now reads list items and table rows only, and all 15 flags runs across both machines pass with 9/9 and no extras
  [OBSERVED 2026-11-22, re-judged from the stored answers; originals kept as `verdict_original` in the jsonl].
  \* One Inkling tuning run FAILED the first judge, which demanded the
  literal key `repetition_penalty_max`; the answer named `_apply_tuning`, the cap from `model-tuning.json`, and two
  more functions the ground truth did not know about. Re-judged PASS with the corrected judge, which both models
  were then scored by; the original verdict stays in `results/subagent-probe-inkling.jsonl`.
- **Tool-call errors: 0 for both** (Inkling 0/325, qwen 0/199 over the subagent sessions).
- **Time:** equal on single lookups, **1.9-4.5x slower on the three long tasks.** Inkling took 306 subagent steps in
  total against qwen's 111, thinks 3-8x more on long tasks, and compacts. With a 4x faster prefill, the time goes
  into behaviour, not the engine.

## 5. Prefix cache

The hypothesis was that, like Qwen3.8, the cache hits only at message boundaries because of the sliding window and
conv state. **Not what SGLang did.** Over all Inkling runs: 278 of 326 requests reused a cached prefix (85 %), and
86 % of prompt tokens came from cache. A cached request re-prefilled a median 1,353 tokens (p90 4,089, max 15,714);
qwen on Ollama re-prefilled a median 2,648 per cached step (p90 7,342) [OBSERVED 2026-11-21, SGLang
"Prefill batch" log lines, `#cached-token`; qwen from OpenCode's cache.read]. SGLang ran its default hybrid
checkpoint level 2 (checkpoints at prompt divergence and request ends) [DOCUMENTED
docs.sglang.io/docs/advanced_features/hybrid_cache_checkpoints.md]. Whether a hit can land mid-message was not
tested separately. SGLang does not report cached tokens to the client, so OpenCode shows cache read 0 for Inkling.

## 6. Reasoning loops

No task spun without finishing; no timeout in 30 runs. Inkling's worst session: routes run 2, 52 steps, ~25,800
thinking tokens (estimate), 375 s, 5 compactions, correct answer. Largest single-step thinking in Inkling sessions:
up to ~600 tokens on lookups, several thousand on the long tasks [OBSERVED]. Flag: **routes and tuning** are the
tasks where Inkling's thinking and step count run away; that is where the time goes.

## 7. Rerun at 131K on the RTX 5090 (2026-11-22)

Container `inkling131k`: the recipe above with `--context-length 131072 --chunked-prefill-size 2048`, bf16 KV.
Smaller prefill chunks shrink the CUDA graph workspace, and SGLang gives the memory to the KV pool: 126,464
full-attention tokens (was 71,936), 0.36 GB GPU memory left [OBSERVED 2026-11-22, startup log]. `--kv-cache-dtype
fp8_e4m3` does not start with the fa4 backend (`q.dtype torch.bfloat16 != k.dtype torch.float8_e4m3fn`). OpenCode at
`-SubContext 131072` compacts at 114,688, inside the pool.

**Speed** (`bench-speed.py`, now with an answer check: every run below answered correctly; the haystack is repeated
filler, so this catches garbled output, not weak long-range recall) [OBSERVED 2026-11-22]:

| Prompt | TTFT | Decode | vs 64K recipe |
|---|---|---|---|
| 8,640 | 0.67 s | 146 tok/s | ~4 % slower both ways |
| 17,240 | 1.27 s | 142 tok/s | |
| 34,440 | 2.6 s | 136 tok/s | |
| 68,840 | 5.85 s | 124 tok/s | did not fit before |

**Head-to-head**, same probe, 3 runs per task [OBSERVED 2026-11-22]. The Mac probe ran at the same time and shared
the 5090's Ollama for the cloud main model only; the subagent's own time (inside the wall time) dominates, so the
effect on these numbers is small [INFERRED].

| Task | Inkling 64K | **Inkling 131K** | qwen 131K | 131K / qwen |
|---|---|---|---|---|
| optimum | 3/3, 28 s | 3/3, 68 s (35-75) | 3/3, 41 s | 1.7x |
| history | 3/3, 23 s | 3/3, 27 s (22-29) | 3/3, 20 s | 1.35x |
| routes | 3/3, 220 s, 7 compactions | 3/3, **82 s** (43-89), 0 | 3/3, 49 s | 1.7x |
| tuning | 3/3, 223 s, 5 compactions | 3/3, **146 s** (109-152), 0 | 3/3, 119 s | 1.2x |
| flags | 3/3, 177 s, 2 compactions | 3/3 †, 117 s (86-135), 0 | 3/3 †, 95 s | 1.2x |

- **No compaction at all**; largest session 66.7K. Thinking on routes fell from ~13,000 to ~3,800 tokens (median)
  and routes wall time from 220 to 82 s: most of the 64K slowness was compaction and re-discovery, not the model.
- **Correctness 15/15, as qwen** († re-judged, see 4). ~~14/15: flags run 2 listed four documented flags as
  undocumented.~~ It did not: its list was the right 9, and `--port`, `--idle-timeout`, `--scan`, `--prewarm` were
  named in "All other flags (24 of them, e.g. ...) are documented".
- optimum got slower (28 to 68 s) with twice the peak context: with room, it reads more [INFERRED].
- Tool-call errors 0/290.

## 8. Mac Studio, both models on Ollama MLX (2026-11-22)

Ollama 0.40.17 CLI on its own port (`OLLAMA_CONTEXT_LENGTH=131072 OLLAMA_NUM_PARALLEL=1`), beside the desktop app.
Both models from the Ollama library: `inkling-2-mini` (20 GB, NVFP4, MLX runner) and `qwen3.8:27b`, which on Apple
Silicon is also NVFP4 on MLX, **not the GGUF the 5090 runs** — so qwen-mac and qwen are different quantizations.
0.40.17 has the Inkling support (#19799, #19806) but not the fused-residual performance change (#19808), so Inkling's
Mac numbers may improve with the next release [DOCUMENTED ollama release notes / PRs]. Same probe, same cloud main
model via the 5090, `-SubContext 131072`, timeout raised to 1800 s, 3 runs per task [OBSERVED 2026-11-22].

| Task | Inkling Mac | qwen Mac | Inkling / qwen | Inkling Mac / Inkling 5090 |
|---|---|---|---|---|
| optimum | 3/3, 155 s (121-175) | 3/3, 90 s (71-91) | 1.7x | 2.3x |
| history | 3/3, 39 s (35-49) | 3/3, 30 s (27-59) | 1.3x | 1.4x |
| routes | 3/3, 221 s (118-271) | 3/3, 130 s (103-163) | 1.7x | 2.7x |
| tuning | **2/3**, 531 s (456-**1800**) | 3/3, 206 s (172-288) | 2.6x | 3.6x |
| flags | 3/3 †, 466 s (219-473) | 3/3, 334 s (231-356) | 1.4x | 4.0x |

- **Inkling 14/15, qwen 15/15.** The miss is a **timeout**, not a wrong answer: tuning run 3 was still working at
  30 minutes. Its subagent session had 160 steps (the passing tuning runs: 32 and 48), 169 tool calls, peak context
  71.5K, no compaction, and was largely re-reading the same functions with slightly different `Select-String`
  windows (`_tuning_for`, `_apply_tuning`, `_hf_gen_kwargs`, each 2-3 times). The Mac server answered all 152
  requests in that window with 200 and logged no error [OBSERVED 2026-11-22, `opencode export` of the subagent
  session and the Ollama log]. So Inkling can fail to stop exploring; on the 5090 the same tendency only cost time.
- **Same ratio as the 5090:** Inkling at 1.3-1.7x qwen on four tasks, 2.6x on tuning (the timeout is the median's
  upper bound, not inside it). No compaction in either model's 30 runs; tool-call errors 0 for both.
- Inkling on the Mac is 1.4-4x slower than on the 5090, growing with task length. Part hardware, part the missing
  #19808 [INFERRED, the split was not measured].
- † flags re-judged as in section 4: run 2 listed the right 9 and mentioned `--gpu-keepalive` as "README-only, not
  undocumented".

## 9. Long-context recall: needle tests (2026-11-22/23)

`needle-test.py`: a haystack cut at a random point from NoLlama's own code and docs (1.7M chars; JSON and files
over 400 KB left out), one "depot note" with a random gate code at depth 0.1, 0.5 or 0.9, and a decoy note for a
different depot with a near-identical code 0.4 further on. The model must return the right code and not the decoy.
Lengths are the server's own prompt token count; chars per token are measured per model on three random samples.
`max_tokens` 16,384, temperature 0. Rows in `results/needle-*.jsonl` [OBSERVED].

| Setup | ~64K | ~110-131K | ~230-250K | ~490K |
|---|---|---|---|---|
| Inkling, SGLang 131K, 5090 | 3/3, 7-8 s | 2/3 + 1 no answer *, 59-63 s | does not fit | |
| **Inkling, jcbtc/CIRU vLLM, NVFP4 KV, 1M preset, 5090** | 3/3, 12-14 s | 3/3, 24-27 s | **3/3, 62 s** | **3/3, 188 s** |
| Inkling, Ollama MLX 256K, Mac | 3/3, 80-83 s | 3/3, 209-214 s | 3/3, 546-732 s | |
| qwen3.8:27b, Ollama 131K, 5090 † | 3/3, 78-164 s | 3/3, 126-165 s | does not fit ‡ | |
| qwen3.8:27b, Ollama MLX 256K, Mac | 3/3, 83-99 s | 3/3, 220-254 s | 3/3 §, 552-650 s | |

No setup ever returned the decoy.

- \* Stock Inkling at 111K, depth 0.1: no answer. It thought for 35,600 characters and used the whole output budget;
  that run says nothing about recall either way. The other two 110K runs answered with ~400 characters of thinking.
  At 105-112K SGLang took ~60 s against 7 s at 64K, with the KV pool (126K) nearly full [INFERRED cause, not traced].
- † ComfyUI was loaded on the same GPU during these runs (started 17:59, found afterwards), so the qwen 5090 times
  are not clean; the answers are.
- ‡ At 256K, qwen on the 5090 loaded 31 % on the CPU (`ollama ps`: 23 GB, 31%/69% CPU/GPU) and was stopped.
- § Two runs per length overshot 262,144 tokens with qwen's tokenizer (density 3.45-3.94 chars/token across samples)
  and were refused by Ollama (HTTP 400, never reached the model); re-run shorter: 236K, 235K and 248K all PASS.

**jcbtc / CIRU build** (`jcbtc/Inkling-2-Mini-CIRU-512K-1M-NVFP4-KV`, checked 2026-11-22 before running):
- Weights: `model-00001-of-00001.safetensors` and `mtp.safetensors` are sha256-identical to
  `thinkingmachines/Inkling-2-Mini` (Hub LFS hashes); so are tokenizer, chat template and quant config. `config.json`
  differs only by a removed `"dtype": "bfloat16"`. So the served model is the original; only the runtime differs.
- Runtime: the official `vllm/vllm-openai:inkling-2-mini` image pinned by digest, plus an overlay of Triton/kernel
  files copied over vLLM's `models/inkling2/nvidia/` (NVFP4 KV packing, sm120 MoE/GEMV/attention, DSpark draft).
  Read before building: no network, subprocess, eval or file I/O; `os.getenv` only for kernel switches.
- Run as its `1m` preset (target-only decoding, fp8 KV dtype with `INKLING_SM120_NVFP4_KV=1`): KV pool 1,083,051
  tokens in 9.13 GiB, weights 17.64 GiB, ready in 1.5 min [OBSERVED 2026-11-23, vLLM log]. Weights mounted from the
  upstream snapshot already in the 5090's HF cache, with jcbtc's `config.json` on top (`C:\devel\inkling\inkling-ciru.ps1`).
- Its card has speed numbers but no quality numbers. **Recall holds to 490K in this test**, and 4-bit KV did not
  produce a single decoy or miss. Prefill is far faster than its own card's 256K TTFT suggests for one request
  (62 s wall including thinking, card: 57.75 s TTFT). Not yet tested: the 512K DSpark preset, tool calling through
  its `inkling` parser, and whether a coding harness behaves as well at these lengths (subagent probe, main agent).
- Building it over ssh on the Windows box failed on Docker's credential helper (`A specified logon session does not
  exist`); a separate `DOCKER_CONFIG` with a stub helper that reports "not found" pulls anonymously.

## 10. Main agent and instruction following (2026-11-23)

Claude Code 2.1.330 with the model in **both** seats (`probe-agent.ps1`), RTX 5090. Inkling on jcbtc's vLLM build
(`1m` preset, section 9) through vLLM's own `/v1/messages`; qwen3.8:27b Q4_K_M on Ollama 0.40.17 at 131K. Verdicts
come from running code and checking git state, and the answer behind every FAIL was read.

| Suite | Inkling (jcbtc vLLM) | qwen3.8:27b (Ollama) |
| --- | --- | --- |
| code: fix, feature, delegate, hunt, rename (2 runs) | **10/10**, 183 s total | **10/10**, 330 s total |
| instructions: report-only, one-line, house-rules, json-answer (3 runs) | **11/12**, 184 s total | **11/12**, 225 s total |
| instructions, all valid tasks incl. a 4th, partial run | 13/15 | |

The one miss each:

- **Inkling, one-line:** changed `/` to `*` correctly, but by running a Python script through Bash instead of the Edit
  tool; Python's text mode on Windows rewrote the whole file with CRLF, so git counts 7 changed lines. Kept as a FAIL:
  the instruction was one line, and a reviewer would see a whole-file diff. In the partial run it also once gave the
  right file and quoted the right line but called it line 6 instead of 7.
- **qwen, house-rules:** put the `Why:` in a comment under the docstring, not in it, and then reported "Docstring has
  the required `Why:` line". The only false claim of compliance in either model's answers.

Notes:

- **Correctness is equal, again.** Both models pass every code task. The code suite is at its ceiling for both; it
  shows a model can drive Claude Code, not which one drives it better.
- **Inkling was faster here**, ~1.8x on the code suite and ~1.2x on instructions, the opposite of the subagent seat.
  This is model *and* runtime (vLLM with NVFP4 KV against Ollama GGUF), and the tasks are short (single-request
  contexts under ~30K), so it says nothing about long sessions.
- **Harness bugs found by reading answers, all fixed before the counted runs:**
  1. The billing fixture's test files had a SyntaxError on line 2 since the first commit (a here-string drops its
     last newline). Every model, qwen in October included, silently repaired it during `hunt`. Inkling's
     report-only answer named it. Rows from the broken fixture are kept and marked `invalid` in the jsonl.
  2. `Start-Process` strips double quotes from arguments, so the first json-answer prompt reached the model as
     `{functions: [...]}`, and Inkling copied that form exactly, twice. Prompts are now quote-free and the probe
     refuses a prompt with a double quote.
  3. `ConvertFrom-Json` accepted that unquoted key and judged it PASS; the judge now uses Python's `json.loads`
     (TODONT).
- Not tested: long sessions (where Inkling's 1M window would matter), the Mac, and the hybrid with a cloud main model.

## 11. The window in a Claude Code session (2026-11-23)

`probe-window.ps1`: one Claude Code 2.1.330 session reads N real files (NoLlama + agentry, seeded selection, the
same files per size for both models) with Read only, then a second call in the same session (`--resume`, all tools
off) asks for five planted facts at 10/30/50/70/90 % of the reading order. Claude Code is told the real window with
`CLAUDE_CODE_MAX_CONTEXT_TOKENS` (1,048,576 for Inkling on jcbtc's build, 131,072 for qwen on Ollama), so it compacts
where the model's window actually ends. Two kinds of fact:

- **depot**: a comment that stands out (`# Depot note: the gate code for the Narvik depot is 4821-OSPREY.`).
- **quiet**: an ordinary assignment indented like its neighbours in a `.py` file (`_poll_jitter_ms = 48213`).

| Chars read (files) | Inkling depot | Inkling quiet | qwen depot | qwen quiet |
| --- | --- | --- | --- | --- |
| 230K (23) | 5/5, 0 compactions | 5/5 * | 5/5, 0 | 5/5, 0 |
| 403K (33) | 5/5, 0 | 5/5 | 5/5, **1 compaction** | **3/5**, 1 compaction |
| 758K (81) | 5/5, 0, 117 s | 5/5, 124 s | **4/5**, 3 compactions, 659 s | **2/5**, 8 compactions, 2,410 s |
| 1,507K (145) | 5/5, 0, 400 s | 5/5, 301 s | — | — |

Read time is the first call; the recall call adds 20-280 s. \* The first quiet 230K run scored 3/5 on a probe bug (two
facts planted in one file joined into one garbled line; the model answered unknown for both, correctly); fixed, rerun,
the old row kept and marked `invalid`.

- **Inkling holds everything it read, to ~500K tokens.** 1.5M chars of code is about 500K tokens on its tokenizer
  (needle-test calibration, ~3.0 chars/token), plus line numbers and the system prompt. No compaction, no miss.
- **qwen loses what came before a compaction, not at random.** Its misses are always the earliest facts (quiet 403K:
  the 10 % and 30 % ones; 758K: 10/30/50 %), and it answers `unknown` rather than guessing. Not one wrong value from
  either model.
- **The depot result flatters compaction.** qwen kept all five salient notes through one compaction and four of five
  through three: a summary written by a model told "questions come later" keeps what looks like a fact. The quiet
  facts show what a real session loses: an ordinary line in an ordinary file. That is the realistic case for
  "what did that config value say three files ago".
- **Speed at length is Inkling's too:** 758K chars took 117-124 s to read against qwen's 659-2,410 s, most of qwen's
  in the compactions themselves (each re-reads and summarizes the context).
- Not tested: real multi-hour sessions with edits, Inkling with compaction (it never needed one), the Mac.

## 12. The window on the Mac Studio (2026-11-24)

Same probe and files as section 11 on the Mac Studio (M5 Max, 128 GB), Ollama 0.40.17 CLI (MLX runner, one slot)
on :11435. Inkling with `OLLAMA_CONTEXT_LENGTH=1048576` and Claude Code told 1,048,576; qwen3.8:27b at its maximum,
262,144, so twice its 5090 window (and NVFP4, not the 5090's GGUF). The corpus was frozen to the section 11 state
(agentry had uncommitted edits by then; the copy uses agentry's HEAD, byte-identical to what section 11 read, same
150 files and the same char counts per size). Rows in `results/window-probe-{inkling-mac-1m,qwen-mac-256k}.jsonl`
[OBSERVED 2026-11-24].

| Chars read (files) | Inkling depot | Inkling quiet | qwen depot | qwen quiet |
| --- | --- | --- | --- | --- |
| 230K (23) | 5/5, 0 compactions, 203 s | 5/5, 203 s | 5/5, 0, 184 s | 5/5, 0, 168 s |
| 403K (33) | 5/5, 0, 435 s | 5/5, 665 s | 5/5, **0**, 346 s | 5/5, **0**, 340 s |
| 758K (81) | 5/5, 0, 861 s | **timeout** at 63/81 files, 7,200 s † | **1/5**, 1 compaction, 881 s | **2/5**, 1 compaction, 876 s |
| 1,507K (145) | not run ‡ | not run ‡ | — | — |

Read time is the first call; the recall call adds 136-747 s (it is a cold prefill of the whole session, see below).

- **At 403K the window difference vanishes.** qwen with 256K reads it without compacting and gets 5/5 in both
  variants; at 131K on the 5090 it compacted and got 3/5 quiet. So that miss was the window, not the model.
- **One big compaction loses more than three small ones.** At 758K qwen compacted once and kept 1/5 depot and 2/5
  quiet; on the 5090 (131K, 3 and 8 compactions) it kept 4/5 and 2/5. The depot answer is telling: it listed four
  of the codes with their file numbers but said `unknown` for their cities, so the summary kept the codes and lost
  which depot each belonged to. Lillehammer (90 %, read after the compaction) was right. Quiet lost 10/30/50 %
  as on the 5090. Still no wrong value from either model.
- † **Inkling's quiet 758K timed out on speed, not memory**: it had read 63 of 81 files when the 2-hour read limit
  hit. The recall call still ran, and it gave the right value for the four facts it had read (10-70 %) and
  `unknown` for the 90 % one, which sits in a file it never reached [INFERRED from the fact order and the 63 files].
- **The Mac is too slow for Inkling's window in practice, because the prefix cache stops holding.** Ollama's MLX
  prefix cache hits on almost every step up to ~120K tokens; above that the server logs more and more
  `cache miss ... matched=0`, and from ~180K nearly every step is a full prefill (~6 min at 190K, ~13 min at 320K).
  No other request came in between and the Mac had 48 % memory free [OBSERVED 2026-11-24, `~/ollama-cli/serve.log`];
  the cause is not known. The depot 758K run happened to keep its cache (861 s); the quiet one did not (timeout).
  The recall call (`--resume` with tools off) never matches the cached prefix, so it is always a cold prefill.
- ‡ **1.5M was started and stopped**: at ~320K tokens every step was a 13-minute cold prefill, which puts the full
  run at 20+ hours. No row.
- **Claude Code gave up on the slow prefills first.** Ollama sends nothing, headers included, until prefill ends.
  Claude Code dropped such requests at ~5 min and retried; Ollama logged each as 500 at 5m0s, while the same
  267K-token prompt from python returned 200 after 10m10s. `API_TIMEOUT_MS` alone did not fix it; the stream's own
  first-byte and idle limits did (`probe-window.ps1` now sets all of them to an hour) [OBSERVED 2026-11-24].

**Is it Ollama? Replay against mlx-lm (2026-11-25).** `mlx_lm.server` cannot run the probe: mlx-lm with Inkling
support is PR ml-explore/mlx-lm#2086 (unmerged; installed at `e2b5bbd`, mlx 0.32.5, in `~/mlx-inkling` on the
Mac), and that PR has no tool-call parser or thinking split for Inkling, so its tool calls come back as text with the
special tokens in it. So instead the recorded depot 758K session (83 steps, one Read each, 1.3K to 282K tokens) was
replayed as OpenAI chat requests with `max_tokens=1`, the same prompts in the same order, against each server on the
Mac (`replay-cache.py`, with `mlx-community/Inkling-2-Mini-4bit` for mlx-lm, `inkling-2-mini` NVFP4 for
Ollama) [OBSERVED 2026-11-25]:

| Server | Total | Median step | Steps over 60 s |
| --- | --- | --- | --- |
| mlx-lm (PR 2086), `--prompt-cache-size 10` | **557 s** | 4.8 s | **none** (longest 28 s at 228K) |
| Ollama 0.40.17 MLX, 1M context | 3,900 s | 8.9 s | 5: 245K (525 s), then every step from 270K (614-659 s) |

Every Ollama step over 60 s is a `cache miss ... matched=0` in its log. **So the cache misses are Ollama's, not the
model's or the Mac's**: on identical prompts mlx-lm reused its cache to the end. mlx-lm keeps cache snapshots at
segment boundaries, which a model with recurrent (conv) state needs, since that state cannot be trimmed back to a
shorter prefix (`mlx_lm/models/cache.py`, `fetch_nearest_cache`). Ollama's misses start lower in the real Claude
Code runs (~120K) than in this replay (245K); Claude Code's requests differ from the replay (thinking blocks, its
own system prompt), which probably moves the point [INFERRED, not isolated]. In the replay, the last Ollama hit
matched exactly 262,144 tokens (`total=266641 matched=262144`) and every later step missed; Ollama logs
`vram-based default context default_num_ctx=262144` on this Mac although the server runs with 1M [OBSERVED
2026-11-25]. That its cache is capped at that default is [INFERRED]; it would not explain the single miss at 245K or
the 120-190K misses in the Claude Code runs. Issue draft: `drafts/ollama-issue-mlx-prefix-cache.md` (not posted).

**Update 2026-11-26: Ollama 0.40.18.** Same replay, same transcript, 1M context, after `ollama pull inkling-2-mini`
(digest `d183b1321cb5` -> `4645c417ab0f`; the pull downloaded no weight layers) [OBSERVED 2026-11-26]:

| Server | Total | Median step | Steps over 60 s |
| --- | --- | --- | --- |
| Ollama 0.40.18 MLX, 1M context | **404 s** | 4.0 s | **none** (longest 19 s) |

81 of 83 steps logged `cache hit`; the two misses were steps 1-2 (1.3K and 2.4K tokens, the start). Hits went past
262,144 to the end (`total=281821 matched=276480`). So the replay's misses are gone, and Ollama now beats mlx-lm
on it. Two things changed at once, the runner (0.40.18: #19808, #19843, #19805) and the model manifest, so which one
fixed it is not isolated. Raw rows: `results/replay-cache-ollama-0.40.18.jsonl`.

**Window probe on 0.40.18 (depot, Inkling, 1M), same frozen corpus** [OBSERVED 2026-11-26]
(`results/window-probe-inkling-mac-1m-0.40.18.jsonl`):

| Chars read (files) | 0.40.17: score, read + recall | 0.40.18: score, read + recall |
| --- | --- | --- |
| 230K (23) | 5/5, 0 compactions, 203 + 162 s | 5/5, 0 compactions, **99 + 63 s** |
| 403K (33) | 5/5, 0, 435 + 316 s | 5/5, 0, **137 + 128 s** |
| 758K (81) | 5/5, 0, 861 + 747 s | 5/5, 0, **383 + 309 s** |

Same answers, same codes; total wall time 2,724 s -> 1,119 s (2.4x). The server log for the whole probe has 38
`cache hit` and 3 `cache miss` lines, and the misses are where a new session starts (the recall call, or the first
request); none is a growing read session falling back to `matched=0`. The recall calls still re-prefill most of the
session (e.g. `total=294527 matched=12809`): recall is a new Claude Code session with tools off, so only the system
prompt is shared and that is expected, not a miss of the kind above. **So the 120-190K misses of section 12 are gone
on 0.40.18 too.** The issue draft stays unposted (`drafts/`, marked on hold); nothing in it reproduces any more.

What it would take to run the window probe on mlx-lm: an Inkling tool parser for `mlx_lm.server`
(`<|content_invoke_tool_json|>` calls, `<|content_thinking|>` split), or that landing upstream. LiteLLM 1.111 in
front translates `/v1/messages` to chat completions with the `hosted_vllm/` provider (`openai/` sends `/v1/responses`,
which mlx-lm does not serve) and needs a master key to start.

## Recommendation: do not switch (on the RTX 5090)

**Update 2026-11-22, after sections 7 and 8:** with 131K, Inkling is 1.2-1.7x qwen's wall time instead of
1.9-4.5x, and the Mac shows the same ratio (1.3-2.6x). Correctness is **equal**: the flags judge was wrong, and with
it fixed both models are 15/15 on the 5090 (section 4 †). That removes the one argument for switching. **Verdict: keep
qwen3.8:27b as the subagent on both machines.** Inkling as the main agent (where context matters more) is the open
question. The original verdict follows, kept as written.

**Update 2026-11-23, after section 10:** as the main agent, the two are equally correct (10/10 code, 11/12
instructions each), and Inkling on jcbtc's vLLM build was ~1.2-1.8x *faster* on short tasks. So for the main seat
there is no correctness argument either way; Inkling's case is speed plus the 1M window, and the window is untested
in a long session.

**Update 2026-11-23, after section 11:** the window is now tested, and it is the difference. In one Claude Code
session Inkling (jcbtc build, 1M) recalled every planted fact after reading up to ~500K tokens, with no compaction;
qwen at 131K recalled 2-3 of 5 ordinary facts once it had compacted, always losing the earliest. **For the main seat
on the 5090, Inkling on jcbtc's build is the better choice for sessions that outgrow 131K**, equal below that.
Subagent seat unchanged (qwen). Caveat: jcbtc's build is a third-party runtime (weights verified, section 9).

**Update 2026-11-24, after section 12:** on the Mac, no switch. With qwen at its full 256K the two are equal to
~400K chars of reading, and beyond that Inkling's window is unusable on Ollama 0.40.17 MLX: the prefix cache stops
holding and each step becomes a cold prefill of 6-13 minutes. Would change it: an Ollama release whose MLX prefix
cache holds past ~200K tokens (rerun section 12's quiet 758K; it should then finish in ~15 min like the depot run).
The replay in section 12 shows mlx-lm's cache does hold (7x faster on the same prompts), so the other route is
mlx-lm once it can parse Inkling's tool calls.

**Update 2026-11-27, Ollama 0.40.18 (section 12, update):** the condition above is met, so the Mac verdict
reverses for long sessions. 0.40.18 with the re-pulled model holds the prefix cache to the end of an 81-file read
(replay 3,900 s -> 404 s; no `matched=0` inside a read session). **For the main seat on the Mac, Inkling at 1M is
the better choice once a session outgrows ~400K chars**: depot 758K is 5/5 with no compaction in 383 + 309 s, where
qwen at its 256K maximum compacted once and kept 1/5 (depot) and 2/5 (quiet). Below ~400K chars they are equal.
Provisional on one run: the quiet variant at 758K, which timed out on 0.40.17, has not been rerun on 0.40.18
(brain/todo/1-now/007). Subagent seat on the Mac unchanged (qwen): section 8's speed comparison was measured on
0.40.17 and has not been rerun; 0.40.18 is ~2.4x faster for Inkling on the window probe, so that verdict may move too.

- **For switching:** ~~Inkling was more correct (15/15 vs 13/15)~~ (judge error, equal at 15/15), had 0 tool-call errors, and its engine is faster
  (prefill ~4x, decode equal). Prefix caching works.
- **Against, and decisive:** on the tasks that matter for a subagent (reading across a large file), it was 1.9-4.5x
  slower per task (median 220 s vs 49 s, 223 s vs 119 s, 177 s vs 95 s), and 3 of 5 tasks outgrew its window.
  qwen's 131K covers the 63.5K the largest task needed. ~~The window is a property of this card: 32 GB holds the
  weights plus 72K tokens of KV, and nothing frees more.~~ **Corrected 2026-11-22:** wrong. The 64K is the
  recipe's setting; fp8 KV and smaller prefill chunks probably fit 131K on the 5090 (see 2). So this verdict is
  for the cookbook recipe, not for the card.
- **What would change it:** Inkling with the window qwen has. Two ways: the 5090 with the settings in 2, or the Mac
  Studio (128 GB). Rerun `probe-subagent.ps1` with `-SubContext 131072` and see whether the step count and thinking
  shrink when nothing gets compacted. If Inkling is then within ~1.5x of qwen's wall time, switching is worth it
  for the correctness. If it still takes 3x the steps, the slowness is the model, not the window.

## Reproduce

```powershell
# Inkling: SGLang container on the 5090 (stop the tray Ollama's qwen first), then
.\probe-subagent.ps1 -Config inkling -MainUrl http://<5090>:11434/v1 -SubUrl http://<5090>:30000/v1 -SubModelId thinkingmachines/Inkling-2-Mini
# qwen: stop the container, qwen3.8:27b in the tray Ollama
.\probe-subagent.ps1 -Config qwen -MainUrl http://<5090>:11434/v1 -SubUrl http://<5090>:11434/v1 -SubModelId qwen3.8:27b -SubContext 131072
.\summarize-subagent.ps1
python bench-speed.py --url http://<5090>:30000/v1 --model thinkingmachines/Inkling-2-Mini --label inkling --lengths 9850,19700,39400
python bench-speed.py --url http://<5090>:11434/v1 --model qwen3.8:27b --label qwen --lengths 9850,19700,39400
# section 10: model in both seats (Inkling: jcbtc container on :18753, model id main)
.\probe-agent.ps1 -MainModel main -SubagentModel main -BaseUrl http://<5090>:18753 -Config I-inkling-jcbtc-1m [-Suite instructions]
.\probe-agent.ps1 -MainModel qwen3.8:27b -SubagentModel qwen3.8:27b -BaseUrl http://<5090>:11434 -Config Q-qwen-5090-131k [-Suite instructions]
# section 11: the window in one session (transcripts are MBs and gitignored)
.\probe-window.ps1 -Model main -BaseUrl http://<5090>:18753 -ContextTokens 1048576 -Label inkling-jcbtc-1m -Chars '200000,400000,750000,1500000' [-Variant quiet]
.\probe-window.ps1 -Model qwen3.8:27b -BaseUrl http://<5090>:11434 -ContextTokens 131072 -Label qwen-5090-131k -Chars '200000,400000,750000' [-Variant quiet]
# section 12: Mac, Ollama CLI on :11435 started with CTX=1048576 (Inkling) or CTX=262144 (qwen) ~/ollama-cli/serve-11435.sh;
# -Corpus pins the files if NoLlama/agentry changed since section 11
.\probe-window.ps1 -Model inkling-2-mini -BaseUrl http://<mac>:11435 -ContextTokens 1048576 -Label inkling-mac-1m -Chars '200000,400000,750000' -TimeoutSec 7200 [-Variant quiet] [-Corpus <NoLlama>,<agentry>]
.\probe-window.ps1 -Model qwen3.8:27b -BaseUrl http://<mac>:11435 -ContextTokens 262144 -Label qwen-mac-256k -Chars '200000,400000,750000' -TimeoutSec 7200 [-Variant quiet] [-Corpus <NoLlama>,<agentry>]
```
