#!/bin/zsh
# Prepare the Mac's Ollama desktop app for the subagent probe: check its settings took, pull inkling-2-mini and
# qwen3.8:27b, and smoke-test a tool call on each. Every step is checked before the next starts; the first failure
# stops the script and says what to fix.
#
# Why check the app's log and not trust the GUI: the settings that matter (network exposure, context length) only
# count once the server restarted with them, and the "server config" log line is the one place that says so
# (TODONT, "Do Not Configure the 5090's Ollama with setx").
# Why these settings: the same as the 5090 probe (one slot, 131K) so the Mac numbers compare with RESULTS-inkling.md.
#
# Before running, in the Ollama app's settings: update the app, turn on "Expose Ollama to the network", set
# context length to 128K. Then:  zsh setup-mac-ollama.zsh   (safe to re-run; pulls are skipped when present)

set -u -o pipefail

CLI=/Applications/Ollama.app/Contents/Resources/ollama
LOG=$HOME/.ollama/logs/server.log
PORT=11434
CTX=131072
MODELS=(inkling-2-mini qwen3.8:27b)
API=http://127.0.0.1:$PORT

step() { print -P "\n%F{cyan}== $1%f" }
ok()   { print -P "%F{green}OK%f  $1" }
warn() { print -P "%F{yellow}WARN%f $1" }
fail() { print -P "%F{red}FAIL%f $1"; exit 1 }

# json <python expression over d>: read JSON on stdin, print the expression. /usr/bin/python3 is present (CLT).
json() { /usr/bin/python3 -c "import json,sys; d=json.load(sys.stdin); print($1)" }

step "1/6 Preconditions"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail "needs macOS on Apple Silicon (got $(uname -sm))"
[[ -x $CLI ]] || fail "no Ollama app CLI at $CLI"
/usr/bin/python3 -c 'pass' 2>/dev/null || fail "/usr/bin/python3 does not run (install Xcode command line tools)"
free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
(( free_gb >= 60 )) || fail "only ${free_gb} GB free in $HOME; the two models need ~40 GB plus headroom"
ok "$(sw_vers -productVersion), $(sysctl -n machdep.cpu.brand_string), ${free_gb} GB free"

step "2/6 The app's server and its settings"
version=$(curl -fs --max-time 5 "$API/api/version" | json 'd["version"]' 2>/dev/null) \
    || fail "the Ollama app does not answer on $API; start it"
ok "server version $version"
[[ -f $LOG ]] || fail "no server log at $LOG"
config=$(grep 'msg="server config"' "$LOG" | tail -1)
[[ -n $config ]] || fail "no \"server config\" line in $LOG; restart the app"
print -r -- "latest server start: ${${config#time=}[1,19]}"
[[ $config == *"OLLAMA_CONTEXT_LENGTH:$CTX "* ]] \
    || fail "server runs with ${${config##*OLLAMA_CONTEXT_LENGTH:}%% *} context, not $CTX: set Context length to 128K in the app's settings"
ok "context $CTX"
[[ $config == *"OLLAMA_HOST:http://0.0.0.0:"* ]] \
    || fail "server listens on ${${config##*OLLAMA_HOST:}%% *}: turn on \"Expose Ollama to the network\" in the app's settings"
ok "exposed to the network"
[[ $config == *"OLLAMA_NUM_PARALLEL:1 "* ]] || warn "OLLAMA_NUM_PARALLEL is not 1; the 5090 probe ran one slot"

step "3/6 Pull ${MODELS[*]}"
for m in $MODELS; do
    if curl -fs "$API/api/tags" | json "any(x['name'] in ('$m', '$m:latest') for x in d['models'])" | grep -q True; then
        ok "$m already present"; continue
    fi
    "$CLI" pull "$m" || fail "pull $m failed (an unknown-model or version error means the app is too old for it)"
    curl -fs "$API/api/tags" | json "any(x['name'] in ('$m', '$m:latest') for x in d['models'])" | grep -q True \
        || fail "$m pulled but not listed by /api/tags"
    ok "$m"
done

step "4/6 Tool-call smoke test (loads each model; the first load takes a while)"
for m in $MODELS; do
    body=$(cat <<EOF
{"model":"$m","stream":false,"options":{"temperature":0},
 "messages":[{"role":"user","content":"What is the weather in Bergen? Use the tool."}],
 "tools":[{"type":"function","function":{"name":"get_weather","description":"Current weather for a city",
   "parameters":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}]}
EOF
)
    resp=$(curl -s --max-time 900 "$API/api/chat" -d "$body")
    err=$(print -r -- "$resp" | json 'd.get("error","")' 2>/dev/null)
    if [[ -n $err ]]; then
        tail -15 "$LOG"
        fail "$m: $err  (unsupported or unknown architecture means Ollama $version is too old for it)"
    fi
    call=$(print -r -- "$resp" | json '[(c["function"]["name"], c["function"]["arguments"]) for c in d["message"].get("tool_calls") or []]' 2>/dev/null)
    [[ $call == *get_weather* && $call == *Bergen* ]] \
        || fail "$m: no get_weather(Bergen) tool call. Reply: $(print -r -- "$resp" | head -c 600)"
    thinking=$(print -r -- "$resp" | json 'len(d["message"].get("thinking") or "")')
    ok "$m -> $call  (thinking: $thinking chars)"
done

step "5/6 Context actually allocated"
ps_out=$(curl -fs "$API/api/ps")
print -r -- "$ps_out" | json '"\n".join("%s: context %s, %.1f GB" % (m["name"], m.get("context_length", "not reported"), m["size"] / 1e9) for m in d["models"])'
verdict=$(print -r -- "$ps_out" | json '"missing" if any("context_length" not in m for m in d["models"]) else all(m["context_length"] == '$CTX' for m in d["models"])')
case $verdict in
    True)    ok "every loaded model at $CTX" ;;
    missing) warn "/api/ps does not report context; step 2's server log check stands" ;;
    *)       fail "a loaded model is not at context $CTX (see above)" ;;
esac

step "6/6 Reachable from the tailnet"
ts_ip=$( (command -v tailscale >/dev/null && tailscale ip -4) 2>/dev/null || ifconfig | awk '/inet 100\./ {print $2; exit}')
[[ -n $ts_ip ]] || fail "no 100.x address found; is Tailscale up?"
curl -fs --max-time 5 "http://$ts_ip:$PORT/api/version" >/dev/null \
    || fail "server does not answer on $ts_ip:$PORT (macOS firewall? allow Ollama in System Settings > Network > Firewall)"
ok "http://$ts_ip:$PORT answers"

print -P "\n%F{green}All steps passed.%f Ollama $version, log: $LOG"
