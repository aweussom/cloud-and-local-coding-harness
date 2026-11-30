# STATUS

2026-11-30. Two harnesses are measured here against the same local hardware: Claude Code (everything on one
Ollama endpoint) and OpenCode 1.18.30 (a provider per agent, so a cloud main model and a local subagent need no
router). A cloud flash model as main with `qwen3.8:27b` on the RTX 5090 as subagent passes every probe task in both.
The Arc Pro B60 behind NoLlama works as a subagent seat but is 5-20x slower than the 5090 and not reliable yet;
the cause is found and is not the prompt cache. On 20 Terminal-Bench 2.1 tasks graded by hidden tests, qwen alone
on the 5090 passes as many as the cloud flash model within run-to-run noise, and telling the cloud model to delegate
to a local subagent saves cloud tokens only on the two tasks where it would otherwise grind to the time limit.

## Verified

- **Terminal-Bench 2.1 subset, OpenCode through Harbor** [OBSERVED 2026-11-28/29, `results/harbor-r{2,3}-*.jsonl`,
  T-008]. 20 tasks chosen by rule (`harbor-subset.txt`), one attempt each, 900 s limit per task, containers on the
  5090 box, both Ollamas 0.40.19. Tokens are the main agent's only.

  | Seat | Passed | Timeouts | Agent time | Input tokens | uncached | Output |
  |---|---|---|---|---|---|---|
  | glm-5.3-flash alone (cloud) | 17 | 1 | 2,967 s | 20.8 M | 1.11 M | 429 K |
  | glm-5.3-flash main, qwen sub on 5090, as configured | 15 | 1 | 2,596 s | 15.5 M | 1.00 M | 404 K |
  | glm-5.3-flash main, qwen sub on Mac, as configured | 18 | 2 | 2,861 s | 12.1 M | 1.21 M | 486 K |
  | qwen3.8:27b alone, 5090 | 15 | 1 | 3,430 s | 6.5 M | 0.39 M | 403 K |
  | qwen3.8:27b alone, Mac Studio | 14 | 4 | 7,414 s | 6.7 M | 0.46 M | 346 K |
  | inkling-2-mini alone, Mac Studio, 1M window | 12 | 4 | 6,453 s | 111.4 M | 2.45 M | 419 K |
  | beam (501B, cloud) | 17 | 0 | 2,967 s | 8.6 M | 1.50 M | 159 K |
  | inkling-2-small (594B, cloud) | 18 | 1 | 1,952 s | 12.6 M | 1.35 M | 321 K |
  | Qwen3.5-122B-A10B 4-bit, Mac Studio, mlx_lm.server behind the owner's gateway | 13 | 1 | 4,232 s | 7.2 M | 0.31 M | 120 K |
  | glm-5.3-flash main told to delegate, qwen on 5090 | 16 | 1 | 5,460 s | 6.7 M | 0.46 M | 260 K |
  | glm-5.3-flash main told to delegate, qwen on Mac | 15 | 2 | 5,166 s | 4.3 M | 0.44 M | 212 K |

  - As configured, the main model never calls the `task` tool (0 of 60 trials), so rows 1-3 are the same thing run
    three times: the noise is 15-18 passes and 12-21 M input tokens.
  - Told to delegate (`prompt-delegate.j2`), it does so in 18 and 19 of 20 trials. Cloud input tokens fall to
    about a third, output to about half, agent time doubles, passes stay inside the noise.
  - The whole saving is two tasks (`gcode-to-text`, failed by every seat; `cobol-modernization`) where the
    undelegated runs spend 3-10 M tokens each up to the time limit. On the other 18 tasks delegation saves nothing:
    4.2-6.5 M input tokens against 3.3-7.6 M, 197-216 K output against 135-160 K, 3,400-3,700 s against 990-1,480 s.
  - qwen alone on the 5090 is inside the cloud model's range at no cloud cost. The same model on the Mac takes
    about twice as long and loses three more tasks to the time limit. Inkling's 1M window means no compaction and
    17 times qwen's input tokens, for the fewest passes.
  - The two large cloud models land where the flash model does (17 and 18 against 15-18), and every seat fails
    `gcode-to-text`: the subset separates local from cloud, not cloud from cloud. A 1.6-bit Beam build on the Mac
    (103 GB, `unsloth/Beam-1.0-501B-A23B-GGUF` UD-IQ1_S) was not tried for that reason.
  - The 122B model on the Mac passes no more than the 27B one (13 against 14) in about half the time. It alone
    fails `build-cython-ext`, `build-pmars` and `log-summary-date-ranges`; whether that is the model or the
    MLX serving path is not known. The server answered every request with 200 [OBSERVED 2026-11-29, its log].
  - In these three seats 11 trials died in container setup (Ubuntu mirrors failing, 2026-11-29 about 09:30-10:30)
    and were rerun the same day; the rerun rows carry `rerun_of`.
  - Not comparable with the Artificial Analysis index: that runs Terminal-Bench 4.x with mini-SWE-agent.

- **Cloud main model, 5090 subagent, OpenCode** [OBSERVED 2026-11-27, `results/subagent-probe-night-A-*.jsonl`].
  Five read-only tasks on a clone of NoLlama, subagent `qwen3.8:27b` on the 5090's Ollama 0.40.18, two runs each.
  All four main models 5/5 in both runs; seconds are the sum of the five tasks:

  | Main model (Ollama Cloud) | Run 1 | Run 2 |
  |---|---|---|
  | glm-5.3-flash | 270 s | 237 s |
  | mimo-v2.6-flash | 335 s | 283 s |
  | deepseek-v4.1-flash | 479 s | 392 s |
  | minimax-m3.1-flash | 483 s | 530 s |

- **OpenCode's prompt layout is already cache-stable against Ollama** [OBSERVED 2026-11-26, `brain/TODONT.md`]:
  each turn extends the previous one and Ollama's `cached_tokens` equals the previous prompt within 4 tokens,
  across agent switches too. No fork of OpenCode for prompt ordering.
- **B60 subagent (NoLlama, OpenVINO 2026.4.1), main glm-5.3-flash** [OBSERVED 2026-11-27,
  `results/subagent-probe-night-{B,C}-*.jsonl`]. Seconds per task, run 1 / run 2, timeout 1800 s:

  | Task | 5090 qwen3.8:27b | B60 Qwen3-Coder-30B | B60 Qwen3.8-27B |
  |---|---|---|---|
  | optimum | 38 / 41 | 216 / 67 | 201 / 245 |
  | tuning | 82 / 73 | 497 / 244 | 1378 / 1662 |
  | routes | 30 / 33 | 1392 / FAIL 8 of 16 | 1076 / timeout |
  | flags | 99 / 70 | timeout / 198 | timeout / 1016 |
  | history | 21 / 20 | 91 / 100 | 130 / 81 |

  Contexts: 65K on the 5090, 60K and 48K on the B60 (what fits beside the weights in 24 GB).
- **Why the B60 is slow** [OBSERVED 2026-11-27, `results/trace/night-*.jsonl` joined with NoLlama's log]:
  - NoLlama's prefix cache hits, also after another agent's request in between (96-98 % of the prompt shared with
    an earlier request, first token in ~0.6 s). It keeps more than one prefix.
  - The 40-100 s waits are requests that add one ~60K-character file read. OpenCode's `read` returns up to 2,000
    lines or 50 KB per call, and its `tool_output` config limit does not apply to it: a tool that sets its own
    `truncated` flag skips the configured truncation [DOCUMENTED opencode v1.18.30,
    `packages/opencode/src/tool/tool.ts`, `read.ts`]. Two such reads fill a 60K-token window, OpenCode compacts,
    the subagent starts over: up to 10 compactions in one task.
  - Prefill on the B60 slows with depth: the same three requests take 9 s (36K chars), +40 s (next 57K), +76 s
    (next 58K), cold or chained alike, and an unchanged prompt returns in 0.1 s, so the cache reuses everything
    and the cost is depth [OBSERVED 2026-11-27, `replay-prefill.py`, twice]. It is not VRAM spill: dedicated memory
    stayed flat at 21.3 GB, shared under 0.4 GB, paging at a median of 0 pages/s during the replay, and
    Qwen3-14B with 9 GB of the card free shows the same shape (6 s, +33 s, +64 s)
    [OBSERVED 2026-11-27, `results/trace/gpu-memory-phaseD.csv`]. Why depth costs this much is not known.
  - **Small reads fix the loop** [OBSERVED 2026-11-27, `results/subagent-probe-night-D-coder-b60-smallreads.jsonl`]:
    with `instructions-small-reads.md` in every agent's system prompt (grep first, `limit` at most 300 lines),
    Qwen3-Coder-30B on the B60 does `routes` in 60 / 98 s (was 1392 s and a FAIL) and `flags` in 244 / 365 s (was
    a timeout and 198 s), with 0-1 compactions. The largest tool result fell from 58K to 36K characters, the next
    largest 13K. `flags` run 2 is scored FAIL by the judge (4 false positives) but its list is the correct 9; the
    extra flags are in the prose around it. Two tasks, two runs.
- **Inkling 2 Mini against qwen3.8:27b**: `RESULTS-inkling.md`. Subagent seat stays qwen on both machines; for
  long main-agent sessions Inkling's 1M window wins, on the 5090 (jcbtc's vLLM build) and on the Mac Studio
  (Ollama 0.40.18 or later) [OBSERVED 2026-11-21 to 2026-11-27].
- **Claude Code against the 5090's Ollama** [OBSERVED 2026-10-29/30, `results/agent-probe-*.jsonl`]:
  `claude-hybrid.ps1` routes Explore and general-purpose subagents to qwen; glm-5.3, glm-5.3-flash,
  minimax-m3.1-flash and mistral-large-4 as main model all pass 5/5 code tasks, as does qwen alone.

## Built, not proven

- `probe-subagent.ps1 -ToolOutputBytes`: writes `tool_output` into OpenCode's config; it has no effect on `read`
  (above), so the "capped" B60 configs measured the same thing as the uncapped one.
- `probe-subagent.ps1`: a subagent call that errored no longer crashes the run (it lost run 2 of the uncapped B60
  config); fixed, not rerun.
- NoLlama request log now prints how much of a prompt an earlier request already had (`prev`, `best`, `new`);
  seen working on the B60 2026-11-27.
- The `flags` judge still counts flags mentioned in prose in some answers (run 2 above); not fixed.
- Smoke test 5: `/model` unchanged after subagent use in an interactive Claude Code session (T-002).

## In flight

- Qwen3.5-122B on the Mac: its three odd failures are unread; a control run of the same model behind Ollama
  (`qwen3.5:122b-a10b`, 81 GB) would separate the model from the MLX serving path.

- B60 subagent: small reads work on two tasks; all five tasks with small reads, on the B60 and as a control on
  the 5090, are not run yet.
- The Terminal-Bench rounds are one attempt per task and T-008 is closed on that. Three attempts would tighten the
  pass counts; they would not change the 18-task finding on delegation [INFERRED from the size of the gap].
- Harbor's job directories (trajectories, the subagent sessions) are on the 5090 box only, in `harbor-bench` under
  the user profile, not copied here.

## Known and accepted

- The Terminal-Bench summaries count the main agent's tokens. The subagent's local tokens are not in them.

- Keep-alive is the 5090 server default, 5 min. A subagent after idle pays a reload, about 20 s seen once (T-004).
- NoLlama reports no cached-token count (genai exposes none on the pipelines it uses), so cache behaviour on the
  B60 is read from first-token time, not from `usage`.

## Blocked on whom

- Owner: pick real backlog tasks (N-001).
- Owner: N-005 (Mac Studio delivery) is done in fact, the machine is in use; the item is still in
  `brain/next/waiting-on-time/`.

---
Replaced, never appended. History is `git log -- STATUS.md`.
