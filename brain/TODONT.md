# The TODONT.md convention

A log of things that were tried and did **not** work, or that work but are not
worth doing. Its purpose is to stop attractive-but-unsuitable ideas being
reintroduced without materially new evidence.

This file is both the explanation and the template. Copy it into your repo as
`TODONT.md` (or `brain/TODONT.md`), header intact, if you do not already have one.

## Why it earns a file of its own

A docstring is the wrong home for a decision that spans the codebase — nobody
looks in `_parse_thing()` to find out why you are not using an ORM. And a
rejected approach has no natural function to attach to, which is exactly why it
gets re-proposed every six months.

The failure this prevents is specific: someone (a colleague, a coding harness,
you in March) proposes the sensible-sounding thing, nobody remembers it was
measured and rejected, and it gets built.

## Rules

- **Log the ones that sound obviously sensible.** Those are precisely the ones
  that come back. "Use embeddings for retrieval" and "cache the last known
  value" both sound like good engineering; both can be wrong for a specific
  reason that took a day to establish.
- **A verdict needs evidence, not an opinion.** A number, a failure mode, a
  reproduction. "It felt slow" is not an entry; "18% recall at top-10 against a
  heuristic prefilter's 100%" is.
- **Say what would change the decision.** Without that the file reads as dogma
  and gets ignored. With it, it is a standing invitation to bring better
  evidence.
- **Update, do not duplicate.** When a verdict narrows or reverses, amend the
  entry with `**Update <date>:** …`. The history of a reversal is worth as much
  as the original.
- **Read it before proposing anything structural.** That is the whole return on
  writing it.

## Entry template

```markdown
## Do Not <the thing>, <scoped how>

**Tested:** <date> with <versions, data, scale>.
   — or —
**Considered:** <date>. <what prompted it>

**Decision:** <the rule, stated so it can be followed without reading on>

### What Was Tried

<enough that someone could repeat it>

### Result

<the numbers, the table, the failure. This is the load-bearing section.>

### Why This Is Rejected

<the mechanism. Not "it was slow" but why it is slow, or why the approach
cannot work for this shape of problem.>

### Would Change This Decision

<the specific, measurable condition. "A model reaching >50% top-10 recall on
the same validation method", not "if things improve".>

### Reproducing the Test

<paths, commands, fixtures — or an honest note that the scripts were
throwaway and what the inputs were>
```

Not every entry needs every section. A "Considered, rejected on reasoning"
entry can be four lines. A tested-and-measured one earns the full shape.

## Worked example, abridged

From the project this toolkit came from — kept because it shows what "evidence,
not opinion" looks like in practice:

```markdown
## Do Not Use Embedding Retrieval for Alarm-to-Ticket Matching

**Tested:** 2026-04-30 with qwen3-embedding:4b (2560 dim) against the live
corpus: 99 tickets, 12 alarms, and the existing matcher's output.

**Decision:** Do not use embeddings, vector similarity, or RAG retrieval to
select the candidates an LLM may inspect.

### Result

Cumulative rank of the known-correct ticket, 11 matched alarms, four input
variants. Best variant reached 2/11 = 18% recall at top-10. The existing
heuristic prefilter delivered 11/11.

Replacing it would have silently removed ~80% of the correct answers before
the LLM ever saw them.

### Why This Is Rejected

This problem is dominated by operational identifier collision, not by broad
semantic similarity. Tickets describing site-wide incidents embed as "broad
outage" and consistently outrank the specific correct ticket. The one alarm
that embedded well used a unique server name — 1 of 11.

### Would Change This Decision

Retest only if the matching ground truth shifts from identifier occurrence
toward genuinely describing the same incident, OR a materially stronger model
demonstrates >50% top-10 recall on the same validation method. A better JSON
parser or a repair loop is not enough; the semantic metric must move.
```

Note what makes it useful: the number that would flip it is stated, so the
entry does not have to be argued with — it has to be beaten.

## Relationship to epistemic tags

They cover different scopes and the boundary is clean:

| | Where | For |
| --- | --- | --- |
| Epistemic tag | Inside a docstring | A claim about *this function* that the code cannot state |
| TODONT entry | Its own file | A decision about *the codebase* that has no function to live in |

An `[INFERRED]` tag that gets chased down and turns out to be a dead end is
often a TODONT entry waiting to be written.

---

# Entries

## Do Not Put Model Routing in ~/.claude or in Shell Env

**Tested:** 2026-10-29, Claude Code 2.1.312.

**Decision:** Routing for a probe or wrapper goes in a settings file passed with `--settings`. Subagents reach the
local model through the `haiku` alias (`ANTHROPIC_DEFAULT_HAIKU_MODEL=<local>`, `CLAUDE_CODE_SUBAGENT_MODEL=haiku`).
Built-in Explore is overridden by name with `--agents`.

### Result

`~/.claude/settings.json` sets `CLAUDE_CODE_SUBAGENT_MODEL=sonnet` with `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` for
everyday use. Settings env outranks shell env [INFERRED, not tested in isolation], so a wrapper that only sets env
would send every subagent to sonnet, which maps to the cloud model. `--settings` ranks above user settings
[DOCUMENTED code.claude.com/docs/en/settings] and routing worked: token use per model shows qwen doing the subagent
work [OBSERVED 2026-10-29, `results/agent-probe-B-hybrid.jsonl`]. Built-in Explore ignores
`CLAUDE_CODE_SUBAGENT_MODEL` [DOCUMENTED code.claude.com/docs/en/subagents].

### Would Change This Decision

The global settings stop forcing a subagent model, or frontmatter `model:` is shown to accept a raw Ollama name
like `qwen3.8:27b` (untested; the alias avoids the question).

## Do Not Configure the 5090's Ollama with setx

**Tested:** 2026-10-29, Ollama 0.40.13 desktop app on Windows (the 5090 box).

**Decision:** Context length goes in the Ollama GUI settings. Check what the server actually got in the
`server config` line of `%LOCALAPPDATA%\Ollama\server.log` on that box, never by assuming.

### Result

After `setx OLLAMA_CONTEXT_LENGTH 65536` (and the others) plus a tray restart, `server.log` showed
`OLLAMA_CONTEXT_LENGTH:32768 OLLAMA_KEEP_ALIVE:5m0s`. After the GUI change, `ollama ps` showed 65536.

### Would Change This Decision

A server log showing the `setx` values after a restart, for example if Ollama runs as a service instead.

## Do Not Pass Arguments with Spaces or Quotes through Start-Process -ArgumentList

**Tested:** 2026-10-29, PowerShell 7, `probe-agent.ps1`.

**Decision:** Quote every argument by hand. Pass JSON as a file (`claude --agents <file>` is allowed with `-p`).

### Result

All tasks ended in 0 s with `Error: Invalid --agents configuration: invalid JSON: JSON Parse error: Expected '}'`.
`Start-Process` joined the array with spaces and dropped the quotes.

### Would Change This Decision

Moving the launcher off `Start-Process`. It is used because `Start-Job` is refused under application-control
policy on some corporate machines (..\nollama scripts/agent-probe.ps1).

## Do Not Read VRAM from ollama ps

**Tested:** 2026-10-29, qwen3.8:27b at 64K context on the RTX 5090.

**Decision:** VRAM headroom comes from Task Manager (or `nvidia-smi`) on the 5090.

### Result

`ollama ps`: 17.6 GB. Task Manager: about 23.5 GB in use, with no display on the card. About 6 GB unreported.

### Would Change This Decision

`ollama ps` matching `nvidia-smi` within 1 GB on the same load.

## Do Not Run Probe Configs in Parallel

**Considered:** 2026-10-29.

**Decision:** One config after another.

### Why This Is Rejected

All configs share the workdir under `%TEMP%`, and the 5090 runs one Ollama slot (`OLLAMA_NUM_PARALLEL=1`), so
parallel runs corrupt each other's fixtures and measure queueing, not the model.

### Would Change This Decision

A per-config workdir plus config D (two slots) proven to fit in VRAM.

## Do Not Use DeepSeek Harness for Scripted Model Evaluation, Yet

**Considered:** 2026-11-21, as the harness for the Inkling 2 Mini subagent evaluation.

**Decision:** Evaluate subagent models with OpenCode 1.x (`probe-subagent.ps1`), not `dsh`.

### Why This Is Rejected

`deepseek-ai/deepseek-harness` is a developer preview whose README says "THERE WILL BE COMPATIBILITY-BREAKING
CHANGES", has no release, and documents only a web UI (`dsh web` on :3080), no headless run [DOCUMENTED repo README,
2026-11-21]. A probe needs a scripted, non-interactive run with machine-readable output; OpenCode 1.x has
`opencode run --format json` and per-agent models across providers, so `dsh` would add a harness to the variables
without adding a capability.

### Would Change This Decision

A documented headless run mode with structured output, and a tagged release.

## Do Not Use fp8 KV Cache with SGLang's fa4 Backend for Inkling 2 Mini

**Tested:** 2026-11-22, `lmsysorg/sglang:inkling-2-mini`, RTX 5090, driver 617.42.

**Decision:** To fit 131K on the 5090, use `--chunked-prefill-size 2048` with bf16 KV, not `--kv-cache-dtype fp8_e4m3`.

### Result

The pool sized fine (252,928 fp8 tokens), then the scheduler died on the first request: `AssertionError: q.dtype
torch.bfloat16 != k.dtype torch.float8_e4m3fn`. The fa4 attention kernel takes queries and keys in one dtype.
bf16 KV with 2048-token prefill chunks gave 126,464 tokens and runs (RESULTS-inkling.md, section 7).

### Would Change This Decision

A SGLang image whose fa4 path accepts fp8 KV, or another attention backend measured at fa4's prefill speed.

## Do Not Judge a List Answer by Every Match in the Text

**Tested:** 2026-11-22, `probe-subagent.ps1` flags task, 15 stored answers (qwen and Inkling, 5090 and Mac).

**Decision:** A judge for "list the X" reads the answer's list items (bullets, numbered lines, table rows) and
only falls back to the whole text when there is no list. Every FAIL gets its answer read before it is reported.

### Result

The old judge counted every `--flag` anywhere in the answer. 4 of 15 runs FAILED with "false positives", and all
4 had exactly the right 9 flags in the list; the extras sat in notes like "`--gpu-keepalive` is README-only, not
undocumented" or "All other flags (e.g. `--port`, `--scan`) are documented". The published comparison had said
"Inkling 15/15, qwen 13/15" and called Inkling more correct; re-judged, both are 15/15.

### Would Change This Decision

Prompts that force a fixed output format (JSON list) so the whole answer is the list.

## Do Not Judge "Valid JSON" with PowerShell's ConvertFrom-Json

**Tested:** 2026-11-23, PowerShell 7, `probe-agent.ps1 -Suite instructions`, json-answer task.

**Decision:** A judge that must decide whether a reply is JSON parses it with Python's `json.loads`, not
`ConvertFrom-Json`.

### Result

Inkling replied `{functions: ["line_total_nok", ...]}` (unquoted key, not JSON) and `ConvertFrom-Json` accepted it,
so the task was judged PASS. Python's `json.loads` rejects it, and rejects a fenced block too.

### Would Change This Decision

A `ConvertFrom-Json` that rejects unquoted keys, shown on that same string.

## Do Not Rely on API_TIMEOUT_MS for a Slow Local Prefill

**Tested:** 2026-11-24, Claude Code 2.1.330 against Ollama 0.40.17 (MLX) on the Mac Studio, `probe-window.ps1`.

**Decision:** A Claude Code run against a server that can take minutes before its first byte sets
`CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS`, `CLAUDE_STREAM_IDLE_TIMEOUT_MS` and `API_FORCE_IDLE_TIMEOUT=0` as well as
`API_TIMEOUT_MS`.

### Result

A cold prefill of ~270K tokens takes ~10 min on the Mac, and Ollama sends nothing (not even headers) until it ends.
Claude Code dropped each request at ~5 min and retried; the server logged them as `500 | 5m0s`, then `5m30s`,
`5m50s`, with `API_TIMEOUT_MS=3600000` set. The same prompt from python got 200 after 10m10s, and
`OLLAMA_LOAD_TIMEOUT=1m` did not cut a 299 s request, so neither Ollama setting was the limit. With the three stream
variables added, the next long run had no 500s. The variable names come from strings in the claude binary
[INFERRED, undocumented, may change between releases].

### Would Change This Decision

Claude Code documenting one timeout that covers time to first byte, or a local server that streams headers before
prefill.

## Do Not Expect the Hybrid Setup to Offload on Small Repos

**Tested:** 2026-10-29, 5 probe tasks, glm-5.3:cloud main, qwen3.8:27b subagents.

**Decision:** Do not count on subagent offload to save cloud quota on small repos. Measure on a large repo before
claiming savings.

### Result

glm started a subagent in 1 task of 5, the one that told it to (`delegate`). In the other 4, qwen had zero token
use, so B behaved as A. Subagents are a repo-size optimisation.

### Would Change This Decision

Probe tasks on a large real repo where Explore gets used unprompted.

## Do Not Fork OpenCode to Stabilise Its Prompt Prefix, Against Ollama

**Tested:** 2026-11-26, OpenCode 1.18.30, Ollama 0.40.18 on the RTX 5090, qwen3.8:27b in the main and subagent seat,
`probe-subagent.ps1 -Only optimum,routes` through `trace-proxy.py`, 19 requests.

**Decision:** Do not reorder, "atomise" or pre-merge OpenCode's prompt to help the prefix cache on Ollama. Measure
the same trace against NoLlama on the B60 before doing any of it there.

### Result

Three prompts reach the server: main (16.9K tokens), explore (9.5K), title (0.6K). Every turn inside one agent
extends the previous request unchanged, and Ollama's `cached_tokens` equals the previous request's `prompt_tokens`
to within 4 tokens (9,529 of 9,533; 16,235 of 16,239). After a switch of agent the server still reused the older
prefix: 16,871 of 18,316 tokens cached on the main agent's turn that followed three explore turns, and 16,363 of
16,865 on the first main turn of the next task, a new session [OBSERVED 2026-11-26,
`results/trace/opencode-qwen-oneslot.jsonl`, `python trace-prefix.py` on it]. What is prefilled is the new tool
result and nothing else.

### Why This Is Rejected

The harness already sends a stable prefix and the server already keeps more than one. There is no reuse left for a
fork to recover; the remaining prefill is content the model has not seen.

### Would Change This Decision

A trace where `prev%` or `cached` drops inside one agent (compaction, a long session, OpenCode 2.x), or a server
that holds one prefix only: not measured for NoLlama/OpenVINO on the B60.

**Update 2026-11-27:** measured for NoLlama/OpenVINO on the B60, and the verdict holds there. After another agent's
request, the subagent's next prompt shares 96-98 % with an earlier request and the first token comes in ~0.6 s, so
NoLlama also keeps more than one prefix [OBSERVED 2026-11-27, `results/trace/night-B-coder-b60-cap12k.jsonl` joined
by request order with `results/trace/night-nollama-Qwen3-Coder-30B-A3B-Instruct-int4-ov.log`].

## Do Not Cap OpenCode's File Reads with `tool_output`

### What Was Tried

`tool_output: {max_lines: 300, max_bytes: 12288}` in `opencode.json` (`probe-subagent.ps1 -ToolOutputBytes 12288`),
to keep a subagent with a 60K-token window on the B60 from filling it with two file reads.

### Verdict

Rejected: it does not touch `read`. Tested 2026-11-27, OpenCode 1.18.30.

### Why This Is Rejected

The capped config still got tool results of 57,175 and 58,220 characters from `read`, ending "(Output capped at
50 KB ...)" [OBSERVED 2026-11-27, `results/trace/night-B-coder-b60-cap12k.jsonl`]. `read` has its own fixed limits
(2,000 lines, 50 KB) and sets `metadata.truncated` itself; the tool wrapper applies the configured truncation only
when a tool has not set that flag [DOCUMENTED opencode v1.18.30, `packages/opencode/src/tool/read.ts` lines 13-16,
`tool.ts` line 131, `truncate.ts` lines 77-81].

### Would Change This Decision

Nothing for `read` short of a change in OpenCode. The setting does apply to tools that leave truncation to the
wrapper (not measured which those are here). To make reads smaller: the `limit` argument, which only the model sets,
so an agent prompt that asks for it.

## Do Not Tell the Cloud Main Agent to Delegate Ordinary Tasks to a Local Subagent

### What Was Tried

OpenCode 1.18.30, glm-5.3-flash (Ollama Cloud) as main agent, qwen3.8:27b on the 5090 or the Mac Studio as
`explore`/`general` subagent, 20 Terminal-Bench 2.1 tasks through Harbor (T-008). First as configured, then with
`prompt-delegate.j2` around every task: hand reading and investigation to a subagent before editing.

### Verdict

Rejected as a way to cut cloud cost on ordinary tasks. Tested 2026-11-28/29, one attempt per task.

### Why This Is Rejected

- As configured the main model never delegates: 0 `task` calls in 60 trials [OBSERVED 2026-11-28,
  `results/harbor-r2-{cloud-glm,hybrid-5090,hybrid-mac}.jsonl`].
- Told to, it delegates in 18 and 19 of 20 trials, and on 18 of the 20 tasks that saves nothing: main-agent input
  4.2-6.5 M tokens against 3.3-7.6 M without, output 197-216 K against 135-160 K, agent time 3,400-3,700 s against
  990-1,480 s, passes 15 of 18 against 14-17 [OBSERVED 2026-11-29, `results/harbor-r3-*.jsonl`].
- The total does fall to about a third (4.3-6.7 M against 12.1-20.8 M input), but all of it comes from two tasks
  where the undelegated agent grinds to the 900 s limit; one of them no seat solves.

### Would Change This Decision

A workload made of long, grinding investigations rather than short tasks: there the subagent is a cheap sink. Or
three attempts per task showing a different picture on the 18 (not expected: the gap in time is threefold). If the
aim is no cloud cost, qwen alone on the 5090 passed 15 of 20, inside the cloud model's 15-18.

## Do Not Run Harbor Against a Remote Docker Engine, or Terminal-Bench 4.x on 27B Local Models

### What Was Tried

Considered 2026-11-28 for T-008: Harbor on this box with `DOCKER_HOST=ssh://` to the 5090 box; and the
Terminal-Bench 4.x task set that Artificial Analysis uses.

### Verdict

Both rejected before a full run.

### Why This Is Rejected

- Harbor bind-mounts each trial's log directories from the machine it runs on [DOCUMENTED harbor 0.27.0,
  `harbor/environments/docker/docker.py`, host mounts]; with a remote engine they land on the remote disk and the
  results do not come back. Run Harbor on the machine that has the Docker engine. On Windows over SSH, start it
  through a scheduled task in the logged-on session: `docker pull` fails in the SSH session with "A specified logon
  session does not exist" [OBSERVED 2026-11-28].
- Terminal-Bench 4.x tasks carry 8-hour agent timeouts and expert estimates of 1.5-60 hours [DOCUMENTED task.toml,
  `terminal-bench/terminal-bench-cpu-only`, 2026-11-28]. Not run: a round would take days and 27B models would
  likely sit at the floor [GUESS].
- More than two containers per chain installing OpenCode at once ran past Harbor's agent-setup timeout on the
  32 GB box [OBSERVED 2026-11-28]; `bench-harbor.ps1` uses two and a fivefold setup timeout.

### Would Change This Decision

A Harbor version that copies logs instead of mounting them; a local model class that scores above the floor on 4.x.

## Do Not Use Qwen3.5-122B-A10B on the Mac Studio as the Local Coding Model

### What Was Tried

The 20-task Terminal-Bench 2.1 subset (T-008 setup, OpenCode 1.18.30, 64K context limit) with Qwen3.5-122B-A10B
4-bit on the M5 Max 128 GB, served two ways: mlx_lm.server 0.32.2 behind the owner's API-key gateway
(`mlx-community/Qwen3.5-122B-A10B-4bit`, 70 GB) and Ollama 0.40.19 (`qwen3.5:122b-a10b`, Q4_K_M, 81 GB).

### Verdict

Rejected in favour of qwen3.8:27b. Tested 2026-11-29/30, one attempt per task.

### Why This Is Rejected

- 13 of 20 through MLX and 11 of 20 through Ollama, against 14 for qwen3.8:27b on the same machine and 15 on the
  5090 [OBSERVED, `results/harbor-r2-local-mac-{mlx-122b,ollama-122b,qwen}.jsonl`, `harbor-r2-local-5090.jsonl`].
- Both serving paths fail the same six tasks (`build-cython-ext`, `db-wal-recovery`, `gcode-to-text`,
  `headless-terminal`, `log-summary-date-ranges`, `regex-log`), so the weakness follows the model. The verifier
  output on three of them shows ordinary task mistakes (a wrong count, an unfinished fix, an instruction not
  followed), not broken tool calls [OBSERVED 2026-11-30].
- It is fast: about 63 tokens/s on either path (10B active parameters) and 4,200-4,600 s agent time against
  7,414 s for the 27B model. Speed is its only advantage, and it costs 70-81 GB of memory.

### Would Change This Decision

A workload where time matters more than three tasks in twenty; or three attempts per task showing the gap is
noise (the seats differ by 1-3 passes, the same size as run-to-run differences seen elsewhere in this round).
