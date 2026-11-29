# T-008: Terminal-Bench subset through Harbor, 5090 and Mac Studio seats

**Started:** 2026-11-28 · **Owner asked for it:** 2026-11-28 ("fixed subset; target this round is RTX 5090 32 GB
calibre cards and the Mac M5 Max 128 GB").

## Question

Does a cloud main model with a local subagent beat the cloud model alone, and how far behind is fully local, on
tasks graded by hidden tests? The five read-only probe tasks pass everywhere and do not separate anything
[OBSERVED 2026-11-27, STATUS.md].

## Setup

- Harbor 0.27.0 (`uv tool install harbor`), Docker Desktop on this box, OpenCode 1.18.30 installed into each task
  container by Harbor's `opencode` adapter [OBSERVED 2026-11-28].
- The adapter passes an OpenCode config overlay through (`agents[].kwargs.opencode_config`), so the provider-per-agent
  layout of `probe-subagent.ps1` runs unchanged [DOCUMENTED harbor 0.27.0, `harbor/agents/installed/opencode.py`].
- Containers reach both Ollama hosts over the tailnet without extra network settings [OBSERVED 2026-11-28].
- Smoke: `fix-git`, qwen3.8:27b on the 5090, reward 1.0; agent 79 s, OpenCode install 147 s, image pull 67 s
  [OBSERVED 2026-11-28].

## Subset

Terminal-Bench **2.1**, 20 of 89 tasks, in `harbor-subset.txt`, chosen by rule from the metadata before any run:
agent timeout <= 900 s, memory <= 2048 MB, difficulty easy or medium, five code/ops categories.

Why not Terminal-Bench 4.x (what Artificial Analysis runs): its tasks carry 8-hour agent timeouts and expert
estimates of 1.5 to 60 hours [DOCUMENTED task.toml, `terminal-bench/terminal-bench-cpu-only`, 2026-11-28]; 27B local
models would sit at the floor and the round would take days [INFERRED]. So these numbers are **not** comparable with
the Artificial Analysis index; they compare our seats with each other.

## Seats (`bench-harbor.ps1`)

| Seat | Main | Subagent |
|---|---|---|
| local-5090 | qwen3.8:27b, 5090 | same |
| hybrid-5090 | glm-5.3-flash, cloud | qwen3.8:27b, 5090 |
| cloud-glm | glm-5.3-flash, cloud | same |
| local-mac-inkling | inkling-2-mini, Mac | same |
| local-mac-qwen | qwen3.8:27b, Mac | same |
| hybrid-mac | glm-5.3-flash, cloud | qwen3.8:27b, Mac |

Per trial: reward, agent seconds, tokens, tool calls, and `task` calls (delegations). A hybrid seat whose main
model never delegates measured the cloud model alone.

## Result 2026-11-29

Rounds r2 (base) and r3 (main agent told to delegate) are done; the table and the reading are in `STATUS.md`,
the rows in `results/harbor-r{2,3}-*.jsonl` [OBSERVED 2026-11-28/29].

- Answer to the question: delegation to a local subagent does not pay on ordinary tasks (no cloud tokens saved on
  18 of 20, three times the agent time). It pays as a sink for long grinding work (2 of 20 tasks). Fully local
  qwen on the 5090 is within the cloud flash model's range.
- Where it ran: Harbor and Docker on the 5090 box, started as scheduled tasks in the logged-on session (docker
  pulls fail from an SSH session there), `OLLAMA_5090_URL=http://host.docker.internal:11434`, the Mac over the
  tailnet. `r1`/`r1b` on the B60 box were aborted (setup timeouts, then an Ollama restart);
  `results/harbor-r1b-*.jsonl` are a cross-check under Ollama 0.40.18 only.
- r3 puts the instruction in the user prompt (`bench-harbor.ps1 -PromptTemplate prompt-delegate.j2`).

## Open

- Three attempts per task (owner's call; not needed for the delegation finding).
- The subagent's token counts, from OpenCode's data directory in each trial folder on the 5090 box (not checked).

## Not in this round

- The B60 (owner's call, 2026-11-28).
- MS-Eval, ClawArena-Team: they grade the main model's delegation choices, not the hardware.
