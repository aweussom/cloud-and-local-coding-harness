#requires -Version 7.0
<#
One unattended night of OpenCode subagent probes: cloud main model, local subagent on the RTX 5090 or the Arc Pro B60.

Why one script: the configs must run one after another (TODONT: one Ollama slot, one shared workdir), each behind
its own pair of trace proxies so trace-prefix.py can read every config's prompts separately, and NoLlama has to be
restarted between B60 models. Nobody is awake to do that by hand.

Phases, in order:
  A  four flash main models, qwen3.8:27b on the 5090 as subagent        -> which main model
  B  glm-5.3-flash main, Qwen3-Coder-30B on the B60 (NoLlama), tool output capped and uncapped -> is the B60 usable
  C  glm-5.3-flash main, Qwen3.8-27B on the B60 (NoLlama), capped       -> same model family as A, other card

    .\night-opencode.ps1 -Url5090 http://<5090>:11434

In: the 5090's Ollama URL ($env:OLLAMA_5090_URL by default). Out: results/subagent-probe-night-*.jsonl (one per
config, from probe-subagent.ps1), results/trace/night-*.jsonl (prompts), results/trace/night-nollama-*.log (server
log with TTFT per request), results/trace/night.log (this script's own progress). A failed config is logged and the
night goes on.
#>
[CmdletBinding()]
param(
    [string] $Url5090 = $env:OLLAMA_5090_URL,
    [int] $Runs = 2,
    [string] $NoLlamaDir = (Join-Path $PSScriptRoot '..\NoLlama'),
    [string] $ModelRoot = (Join-Path $env:USERPROFILE 'models'),
    [string[]] $Phases = @('A', 'B', 'C')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $Url5090) { Write-Host 'ERROR: pass -Url5090 or set OLLAMA_5090_URL' -ForegroundColor Red; exit 2 }

$trace_dir = Join-Path $PSScriptRoot 'results' 'trace'
New-Item -ItemType Directory -Path $trace_dir -Force | Out-Null
$night_log = Join-Path $trace_dir 'night.log'

function Write-Night {
    # One timestamped line to the console and to night.log.
    # Why a file: the console of an overnight run is gone by morning. In: the text. Out: nothing.
    param([string]$Text)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Text"
    Write-Host $line
    Add-Content -Path $night_log -Value $line -Encoding utf8
}

function Invoke-Config {
    # Run the five probe tasks for one config, $Runs times, behind a fresh pair of trace proxies.
    # Why a child pwsh: probe-subagent.ps1 ends with `exit`, which would end this script too.
    # In: config name, main model id, subagent base URL (no /v1) and model id, subagent context limit, tool-output
    # cap in bytes (0 = none), per-task timeout. Out: nothing; a failure is logged and swallowed so the night goes on.
    # $Extra: further probe-subagent.ps1 arguments, passed through as written (phase D: -Only, -InstructionsFile).
    param([string]$Name, [string]$Main, [string]$SubBase, [string]$SubModel, [int]$SubContext, [int]$Cap, [int]$Timeout,
        [string[]]$Extra = @())
    $trace = Join-Path $trace_dir "night-$Name.jsonl"
    Write-Night "config $Name : main=$Main sub=$SubModel at $SubBase cap=$Cap"
    $proxy = Join-Path $PSScriptRoot 'trace-proxy.py'
    $p_main = Start-Process python -ArgumentList "`"$proxy`" --listen 18121 --upstream $Url5090 --label main --out `"$trace`"" -PassThru -WindowStyle Hidden
    $p_sub = Start-Process python -ArgumentList "`"$proxy`" --listen 18122 --upstream $SubBase --label sub --out `"$trace`"" -PassThru -WindowStyle Hidden
    Start-Sleep -Seconds 2
    try {
        foreach ($run in 1..$Runs) {
            $out = pwsh -NoProfile -File (Join-Path $PSScriptRoot 'probe-subagent.ps1') -Config "night-$Name" `
                -MainUrl http://127.0.0.1:18121/v1 -MainModelId $Main -SubUrl http://127.0.0.1:18122/v1 -SubModelId $SubModel `
                -SubContext $SubContext -ToolOutputBytes $Cap -TimeoutSec $Timeout @Extra 2>&1
            $out | Select-Object -Last 8 | ForEach-Object { Write-Night "  $_" }
        }
    } catch {
        Write-Night "config $Name FAILED: $($_.Exception.Message)"
    } finally {
        # By port, not by $p_main.Id: `python` here is the WindowsApps launcher, the proxy runs as its child
        # python3.12.exe, and stopping the launcher left both proxies listening [OBSERVED 2026-11-27].
        Get-NetTCPConnection -LocalPort 18121, 18122 -State Listen -ErrorAction SilentlyContinue |
            ForEach-Object { & taskkill.exe /PID $_.OwningProcess /T /F *> $null }
        Start-Sleep -Seconds 2
    }
}

function Start-NoLlama {
    # Start NoLlama on the B60 with one model and wait until its slot reports ready.
    # Why --no-prewarm: prewarm-8000.json holds an old OpenCode main prompt, not the explore prompt these runs send;
    # warming it would spend pool on a prefix that cannot hit. Why --ollama-port 0: this box has Ollama on 11434.
    # In: model directory name, KV pool GB. Out: the process and the model id the server advertises; throws if the
    # server is not ready in 10 minutes.
    param([string]$ModelDir, [int]$PoolGb)
    # Timestamped: a second start of the same model overwrote the first one's log [OBSERVED 2026-11-27, phase D].
    $log = Join-Path $trace_dir "night-nollama-$ModelDir-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
    $py = Join-Path $NoLlamaDir 'venv\Scripts\python.exe'
    $argv = "nollama.py --port 8000 --ollama-port 0 --device GPU --model-dir `"$(Join-Path $ModelRoot $ModelDir)`" --cache-size-gb $PoolGb --idle-timeout 0 --no-prewarm"
    $proc = Start-Process $py -ArgumentList $argv -WorkingDirectory $NoLlamaDir -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput $log -RedirectStandardError "$log.err"
    $deadline = (Get-Date).AddMinutes(10)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        if ($proc.HasExited) { throw "NoLlama exited during load, see $log.err" }
        try { if ((Invoke-RestMethod http://127.0.0.1:8000/health -TimeoutSec 3).status -eq 'ready') { break } } catch { }
    }
    $id = (Invoke-RestMethod http://127.0.0.1:8000/v1/models -TimeoutSec 10).data[0].id
    Write-Night "NoLlama ready: $id, pool $PoolGb GB, log $log"
    [PSCustomObject]@{ Process = $proc; ModelId = $id }
}

function Stop-NoLlama {
    # Stop a NoLlama started here and wait until the port is free, so the next model does not load beside it.
    # In: the object from Start-NoLlama. Out: nothing.
    param($Server)
    & taskkill.exe /PID $Server.Process.Id /T /F *> $null
    Start-Sleep -Seconds 10
}

Write-Night "=== night run, phases $($Phases -join ','), $Runs runs per config ==="

if ($Phases -contains 'A') {
    foreach ($main in 'glm-5.3-flash', 'minimax-m3.1-flash', 'mimo-v2.6-flash', 'deepseek-v4.1-flash') {
        Invoke-Config -Name "A-$main" -Main "${main}:cloud" -SubBase $Url5090 -SubModel 'qwen3.8:27b' -SubContext 65536 -Cap 0 -Timeout 900
    }
}

if ($Phases -contains 'B') {
    try {
        $server = Start-NoLlama -ModelDir 'Qwen3-Coder-30B-A3B-Instruct-int4-ov' -PoolGb 6
        Invoke-Config -Name 'B-coder-b60-cap12k' -Main 'glm-5.3-flash:cloud' -SubBase http://127.0.0.1:8000 -SubModel $server.ModelId -SubContext 60000 -Cap 12288 -Timeout 1800
        Invoke-Config -Name 'B-coder-b60-nocap' -Main 'glm-5.3-flash:cloud' -SubBase http://127.0.0.1:8000 -SubModel $server.ModelId -SubContext 60000 -Cap 0 -Timeout 1800
        Stop-NoLlama $server
    } catch { Write-Night "phase B FAILED: $($_.Exception.Message)" }
}

if ($Phases -contains 'C') {
    try {
        $server = Start-NoLlama -ModelDir 'Qwen3.8-27B-int4-ov' -PoolGb 5
        Invoke-Config -Name 'C-qwen38-b60-cap12k' -Main 'glm-5.3-flash:cloud' -SubBase http://127.0.0.1:8000 -SubModel $server.ModelId -SubContext 48000 -Cap 12288 -Timeout 1800
        Stop-NoLlama $server
    } catch { Write-Night "phase C FAILED: $($_.Exception.Message)" }
}

if ($Phases -contains 'D') {
    # Not part of the default night: the follow-up to phase B. First the prefill timing (is the second 60K read slow
    # because of depth or because the cache missed), then the two tasks that failed or timed out, with the subagent
    # told to read in small pieces.
    try {
        $server = Start-NoLlama -ModelDir 'Qwen3-Coder-30B-A3B-Instruct-int4-ov' -PoolGb 6
        $replay = python (Join-Path $PSScriptRoot 'replay-prefill.py') --trace (Join-Path $trace_dir 'night-B-coder-b60-cap12k.jsonl') `
            --rows 40,41,42 --url http://127.0.0.1:8000 2>&1
        $replay | ForEach-Object { Write-Night "  replay: $_" }
        Invoke-Config -Name 'D-coder-b60-smallreads' -Main 'glm-5.3-flash:cloud' -SubBase http://127.0.0.1:8000 -SubModel $server.ModelId `
            -SubContext 60000 -Cap 0 -Timeout 1800 `
            -Extra '-Only', 'routes,flags', '-InstructionsFile', (Join-Path $PSScriptRoot 'instructions-small-reads.md')
        Stop-NoLlama $server
    } catch { Write-Night "phase D FAILED: $($_.Exception.Message)" }
}

if ($Phases -contains 'E') {
    # Prefill timing only, on the 30B model and on one that leaves ~9 GB of the card free, with
    # watch-gpu-memory.ps1 running beside it: does prefill slow with depth because the KV cache spills out of VRAM?
    foreach ($m in @(@('Qwen3-Coder-30B-A3B-Instruct-int4-ov', 6), @('Qwen3-14B-int4-ov', 6))) {
        try {
            $server = Start-NoLlama -ModelDir $m[0] -PoolGb $m[1]
            $replay = python (Join-Path $PSScriptRoot 'replay-prefill.py') --trace (Join-Path $trace_dir 'night-B-coder-b60-cap12k.jsonl') `
                --rows 40,41,42 --url http://127.0.0.1:8000 2>&1
            $replay | ForEach-Object { Write-Night "  replay $($m[0]): $_" }
            Stop-NoLlama $server
        } catch { Write-Night "phase E $($m[0]) FAILED: $($_.Exception.Message)" }
    }
}

Write-Night '=== night run done ==='
