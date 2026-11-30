#requires -Version 7.0
<#
Run the fixed Terminal-Bench 2.1 subset through Harbor with OpenCode as the harness, for one or more "seats".

Why: the five read-only probe tasks do not separate the models on quality (STATUS.md). Terminal-Bench tasks are
graded by hidden tests in a container, so they do, and the numbers can be held against published ones. Harbor's
`opencode` adapter takes an OpenCode config overlay, so the cloud-main/local-subagent layout of probe-subagent.ps1
runs unchanged (T-008).

A seat is who answers as main agent and who answers as subagent (explore, general):

  local-5090        qwen3.8:27b on the 5090 for everything
  hybrid-5090       glm-5.3-flash (Ollama Cloud) main, qwen3.8:27b on the 5090 as subagent
  cloud-glm         glm-5.3-flash for everything: the baseline the hybrid seats must beat
  cloud-beam        beam (501B, Ollama Cloud) for everything
  cloud-inkling-small  inkling-2-small (Ollama Cloud) for everything
  local-mac-inkling inkling-2-mini on the Mac Studio for everything
  local-mac-qwen    qwen3.8:27b on the Mac Studio for everything
  hybrid-mac        glm-5.3-flash main, qwen3.8:27b on the Mac Studio as subagent
  local-mac-ollama-122b  qwen3.5:122b-a10b (Q4_K_M) on the Mac Studio's Ollama, for everything
  local-mac-mlx-122b  Qwen3.5-122B-A10B 4-bit on the Mac Studio through the MLX gateway ($env:MLX_GATEWAY_URL,
                    $env:MLX_GATEWAY_KEY), for everything

    .\bench-harbor.ps1 -Seats local-5090,hybrid-5090,cloud-glm
    .\bench-harbor.ps1 -Seats local-mac-inkling,hybrid-mac -Round r1

Seats run one after another (one Ollama slot per machine, TODONT); start a second instance for the other machine.
Cloud models go through the 5090's Ollama, which is signed in to Ollama Cloud.

In: seat names, the two Ollama URLs ($env:OLLAMA_5090_URL, $env:OLLAMA_MAC_URL; never written to a tracked file),
attempts per task, a round label, the task directory from `harbor datasets download`.
-PromptTemplate wraps every task instruction in a Jinja2 file (round r3: prompt-delegate.j2).
Out: results/harbor/<round>-<seat>/ (Harbor's job directory: trajectories, logs; gitignored, holds host addresses)
and results/harbor-<round>-<seat>.jsonl (one row per trial, from harbor-summary.py, no addresses). A failed seat is
logged and the next one runs.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string[]] $Seats,
    [string] $Url5090 = $env:OLLAMA_5090_URL,
    [string] $UrlMac = $env:OLLAMA_MAC_URL,
    [int] $Attempts = 1,
    [string] $Round = 'r1',
    [string] $TaskDir = (Join-Path $env:USERPROFILE 'harbor-data\terminal-bench-2-1'),
    [string] $SubsetFile = (Join-Path $PSScriptRoot 'harbor-subset.txt'),
    [string[]] $Only = @(),
    # Jinja2 file wrapped around every task instruction (must contain {{ instruction }}); round r3 uses
    # prompt-delegate.j2 to make the main agent delegate. Empty = the task instruction as it is.
    [string] $PromptTemplate = '',
    [string] $OpenCodeVersion = '1.18.30'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$env:PYTHONIOENCODING = 'utf-8'

$Seats = @($Seats | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $Url5090) { Write-Host 'ERROR: pass -Url5090 or set OLLAMA_5090_URL' -ForegroundColor Red; exit 2 }

$out_dir = Join-Path $PSScriptRoot 'results' 'harbor'
New-Item -ItemType Directory -Path $out_dir -Force | Out-Null
$bench_log = Join-Path $out_dir 'bench.log'

$tasks = @(Get-Content $SubsetFile | Where-Object { $_ -and -not $_.StartsWith('#') })
if ($Only.Count -gt 0) { $tasks = @($tasks | Where-Object { $Only -contains $_ }) }
if ($tasks.Count -eq 0) { Write-Host 'ERROR: no tasks selected' -ForegroundColor Red; exit 2 }

function Write-Bench {
    # One timestamped line to the console and to results/harbor/bench.log.
    # Why a file: these runs take hours and are started detached. In: the text. Out: nothing.
    param([string]$Text)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Text"
    Write-Host $line
    Add-Content -Path $bench_log -Value $line -Encoding utf8
}

function New-Provider {
    # One OpenCode provider block for an OpenAI-compatible endpoint with a single model.
    # Why the long timeouts: a local model can take minutes before its first token on a deep prompt (STATUS.md).
    # In: base URL without /v1, model id, context limit in tokens, API key (Ollama ignores it; the MLX gateway on
    # the Mac checks it). Out: the provider hashtable.
    param([string]$BaseUrl, [string]$ModelId, [int]$Context, [string]$ApiKey = 'ollama')
    @{ npm = '@ai-sdk/openai-compatible'
        options = @{ baseURL = "$BaseUrl/v1"; apiKey = $ApiKey; chunkTimeout = 1800000; headerTimeout = 1800000 }
        models = @{ $ModelId = @{ limit = @{ context = $Context; output = 16384 } } } }
}

function Get-SeatConfig {
    # The model Harbor starts OpenCode with, and the OpenCode config overlay, for one seat.
    # Why provider names main/sub: same names as probe-subagent.ps1, so traces and results read alike.
    # In: seat name. Out: object with Model ('provider/id') and Overlay (hashtable); throws on an unknown seat or a
    # missing Mac URL.
    param([string]$Seat)
    $glm = 'glm-5.3-flash:cloud'
    $qwen = 'qwen3.8:27b'
    $inkling = 'inkling-2-mini:latest'
    $needs_mac = $Seat -in 'local-mac-inkling', 'local-mac-qwen', 'hybrid-mac', 'local-mac-ollama-122b'
    if ($needs_mac -and -not $UrlMac) { throw "seat $Seat needs -UrlMac or OLLAMA_MAC_URL" }
    $sub_agents = @{ explore = @{ model = "sub/$qwen" }; general = @{ model = "sub/$qwen" } }
    switch ($Seat) {
        'local-5090' { $model = "sub/$qwen"; $overlay = @{ provider = @{ sub = New-Provider $Url5090 $qwen 65536 } } }
        # The control for local-mac-mlx-122b: same model and quantization class, served by Ollama instead of MLX.
        'local-mac-ollama-122b' { $model = 'sub/qwen3.5:122b-a10b'; $overlay = @{ provider = @{ sub = New-Provider $UrlMac 'qwen3.5:122b-a10b' 65536 } } }
        'local-mac-qwen' { $model = "sub/$qwen"; $overlay = @{ provider = @{ sub = New-Provider $UrlMac $qwen 65536 } } }
        # 1M: the window RESULTS-inkling.md section 12 measured on the Mac with Ollama 0.40.18.
        'local-mac-inkling' { $model = "sub/$inkling"; $overlay = @{ provider = @{ sub = New-Provider $UrlMac $inkling 1000000 } } }
        # mlx_lm.server behind the owner's API-key gateway on the Mac; URL and key come from the environment only.
        'local-mac-mlx-122b' {
            if (-not $env:MLX_GATEWAY_URL -or -not $env:MLX_GATEWAY_KEY) { throw "seat $Seat needs MLX_GATEWAY_URL and MLX_GATEWAY_KEY" }
            $big = 'mlx-community/Qwen3.5-122B-A10B-4bit'
            $model = "sub/$big"; $overlay = @{ provider = @{ sub = New-Provider $env:MLX_GATEWAY_URL $big 65536 $env:MLX_GATEWAY_KEY } }
        }
        'cloud-glm' { $model = "main/$glm"; $overlay = @{ provider = @{ main = New-Provider $Url5090 $glm 128000 } } }
        # Two large cloud models as upper marks: Beam 501B (is a 1-bit local build worth trying on the Mac?) and
        # Inkling 2 Small, the big sibling of the local Mini. Same 128K limit as cloud-glm so OpenCode compacts alike.
        'cloud-beam' { $model = 'main/beam:cloud'; $overlay = @{ provider = @{ main = New-Provider $Url5090 'beam:cloud' 128000 } } }
        'cloud-inkling-small' { $model = 'main/inkling-2-small:cloud'; $overlay = @{ provider = @{ main = New-Provider $Url5090 'inkling-2-small:cloud' 128000 } } }
        'hybrid-5090' {
            $model = "main/$glm"
            $overlay = @{ provider = @{ main = New-Provider $Url5090 $glm 128000; sub = New-Provider $Url5090 $qwen 65536 }; agent = $sub_agents }
        }
        'hybrid-mac' {
            $model = "main/$glm"
            $overlay = @{ provider = @{ main = New-Provider $Url5090 $glm 128000; sub = New-Provider $UrlMac $qwen 65536 }; agent = $sub_agents }
        }
        default { throw "unknown seat: $Seat" }
    }
    [PSCustomObject]@{ Model = $model; Overlay = $overlay }
}

Write-Bench "=== bench-harbor round $Round, seats $($Seats -join ','), $($tasks.Count) tasks, $Attempts attempt(s) ==="

foreach ($seat in $Seats) {
    try {
        $cfg = Get-SeatConfig $seat
        $job_name = "$Round-$seat"
        $kwargs = @{ version = $OpenCodeVersion; opencode_config = $cfg.Overlay }
        # A template in the user prompt, not `instructions` in the config: OpenCode runs inside the task container,
        # where a config path to a file on this machine does not exist.
        if ($PromptTemplate) { $kwargs.prompt_template_path = ((Resolve-Path $PromptTemplate).Path -replace '\\', '/') }
        $job = [ordered]@{
            job_name            = $job_name
            jobs_dir            = $out_dir
            n_attempts          = $Attempts
            # Two containers may build and install OpenCode at once; only one talks to the model at a time.
            # With three per chain and two chains, the Node install ran past Harbor's setup timeout and the trials
            # ended in AgentSetupTimeoutError before reaching the model [OBSERVED 2026-11-28, first r1 start].
            n_concurrent_trials = 2
            agent_setup_timeout_multiplier = 5.0
            agents              = @(@{ name = 'opencode'; model_name = $cfg.Model; kwargs = $kwargs })
            datasets            = @(@{ path = ($TaskDir -replace '\\', '/'); task_names = $tasks })
        }
        $job_file = Join-Path $out_dir "$job_name.job.json"
        $job | ConvertTo-Json -Depth 12 | Set-Content -Path $job_file -Encoding utf8
        Write-Bench "seat $seat : model $($cfg.Model), job $job_name"
        $out = harbor run -c $job_file -y --n-concurrent-agents 1 2>&1
        $out | Select-Object -Last 14 | ForEach-Object { Write-Bench "  $_" }
        $summary = Join-Path $PSScriptRoot 'results' "harbor-$job_name.jsonl"
        $line = python (Join-Path $PSScriptRoot 'harbor-summary.py') --job (Join-Path $out_dir $job_name) --seat $seat --out $summary 2>&1
        $line | ForEach-Object { Write-Bench "  $_" }
    } catch {
        Write-Bench "seat $seat FAILED: $($_.Exception.Message)"
    }
}

Write-Bench "=== bench-harbor round $Round done: $($Seats -join ',') ==="
