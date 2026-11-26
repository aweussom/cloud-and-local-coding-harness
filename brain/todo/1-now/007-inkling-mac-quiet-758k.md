# T-007: Inkling on the Mac, quiet variant at 758K, on Ollama 0.40.18

On 0.40.17 the quiet run at 758K chars (81 files) timed out at 63/81 files after 7,200 s, because the MLX prefix
cache stopped holding (RESULTS-inkling.md, section 12). 0.40.18 fixed the cache: the depot run at 758K went from
861 + 747 s to 383 + 309 s, 5/5. The quiet run is the one result that still says "Inkling fails at 758K on the Mac".

- [ ] Mac: Ollama CLI 0.40.18 on :11435 with `CTX=1048576 zsh ~/ollama-cli/serve-11435.sh`, model digest
      `4645c417ab0f`. Nothing else running probes against it (one slot, shared WorkDir).
- [ ] Run `probe-window.ps1 -Model inkling-2-mini -BaseUrl <mac>:11435 -ContextTokens 1048576
      -Label inkling-mac-1m-0.40.18 -Chars '750000' -Variant quiet -TimeoutSec 7200 -Corpus <frozen corpus>`
      (frozen 150-file corpus, as in section 12). Launch detached; Claude Code's background reaper kills long runs.
- [ ] Expect ~15 min if the cache holds. Check `~/ollama-cli/serve.log` for `cache miss ... matched=0` inside the
      read session.
- [ ] Result into section 12 and the Mac recommendation in RESULTS-inkling.md (it is provisional on this run).
