#requires -Version 7.0
<#
Does a long Claude Code session keep what it read? The context-window test for a main-agent model.

Why: needle-test.py proves a model recalls a fact from one long prompt. A harness session is different: the context
grows over many tool calls, Claude Code compacts when it believes the window is full, and every Read result carries
line numbers. A 1M-token window is only worth something if a session that has read 500K tokens can still answer from
them. This puts that to the test with a real repo's files and planted facts.

Two `claude -p` calls in one session (--session-id, then --resume):
  1. read  - read every file listed in FILES.txt completely with the Read tool, nothing else allowed.
  2. recall - with every tool disabled, give the gate codes of five depots. Five planted lines, one per file at 10, 30,
             50, 70 and 90 % of the reading order, say "the gate code for the <City> depot is <code>". The codes are
             random, so the only source is the session's own context.

    .\probe-window.ps1 -Model main -BaseUrl http://<5090>:18753 -ContextTokens 1048576 -Label inkling-jcbtc -Chars 200000,750000,1500000
    .\probe-window.ps1 -Model qwen3.8:27b -BaseUrl http://<5090>:11434 -ContextTokens 131072 -Label qwen-5090 -Chars 200000,750000

In: endpoint, model, the window Claude Code is told (CLAUDE_CODE_MAX_CONTEXT_TOKENS), haystack sizes in characters of
file text (the same for every model; tokens differ by tokenizer). Out: one line per size, a JSONL row per size in
results/window-probe-<label>.jsonl (codes found, files read, compactions, seconds), transcripts in
results/window-probe/. Score is codes recalled out of 5; a compaction that dropped the codes is the expected failure
for a window too small, and is recorded as such, not hidden.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Model,
    [Parameter(Mandatory)] [string] $BaseUrl,
    [Parameter(Mandatory)] [int] $ContextTokens,
    [Parameter(Mandatory)] [string] $Label,
    [string] $Chars = '200000,750000',
    # Comma-separated repo roots. NoLlama alone holds ~1.0M chars of files the Read tool takes whole; with agentry
    # it is ~1.6M, enough for the 1.5M-char (~500K-token) size [OBSERVED 2026-11-23].
    [string] $Corpus = ((Join-Path $PSScriptRoot '..' 'NoLlama') + ',' + (Join-Path $PSScriptRoot '..' 'agentry')),
    [int] $Seed = 1,
    [ValidateSet('depot', 'quiet')] [string] $Variant = 'depot',
    [int] $TimeoutSec = 3600,
    [string] $WorkDir = (Join-Path ([System.IO.Path]::GetTempPath()) 'claude-window-probe')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# depot: a comment line that stands out ("Depot note: the gate code for the Narvik depot is 4821-OSPREY"). A
# compaction summary written by a model told "questions come later" may keep it, and qwen's did [OBSERVED 2026-11-23,
# 5/5 after one compaction at 403K chars]. quiet: an ordinary assignment (`_poll_jitter_ms = 48213`) indented like
# its neighbours in a .py file, which no summary has a reason to keep; only a window that still holds the text answers.
$Keys = if ($Variant -eq 'quiet') { @('_poll_jitter_ms', '_spill_batch_rows', '_stale_grace_s', '_drain_window_ms', '_retry_ceiling') }
        else { @('Narvik', 'Hamar', 'Molde', 'Kongsberg', 'Lillehammer') }

function Get-CorpusFiles {
    # The repo's text files, in a stable order, that the Read tool takes whole.
    # Why: a file over 256 KB is refused without offset/limit [DOCUMENTED code.claude.com/docs/en/tools-reference,
    # "Large files"]; paging would test the model's paging, not its memory. venv/.git/node_modules skipped as in
    # needle-test.py. In: repo root. Out: FileInfo objects sorted by relative path.
    param([string]$Root)
    $exts = '.py', '.md', '.ps1', '.js', '.html', '.css'
    Get-ChildItem -Path $Root -Recurse -File |
        Where-Object { $exts -contains $_.Extension -and $_.FullName -notmatch '\\(venv[^\\]*|\.git|node_modules|site-packages)\\' -and $_.Length -lt 60000 -and $_.Length -gt 2000 } |
        Sort-Object { [System.IO.Path]::GetRelativePath($Root, $_.FullName) }
}

function New-WindowFixture {
    # Copy a seeded random selection of files totalling about $Budget chars and plant one depot line in five of them.
    # Why: seeded shuffle so every model reads the same files in the same order at a given size; the planted line goes
    # mid-file at a line break, where it reads like any other comment. In: dir, files, char budget, Random.
    # Out: hashtable City -> code, plus FILES.txt (reading order) in the dir; the fixture is a git repo so stray
    # writes would show.
    param([string]$Dir, [object[]]$Files, [int]$Budget, [System.Random]$Rng)
    Remove-Item -Recurse -Force $Dir -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $pool = [System.Collections.Generic.List[object]]::new($Files)
    $chosen = @()
    $total = 0
    while ($total -lt $Budget -and $pool.Count -gt 0) {
        $i = $Rng.Next($pool.Count)
        $chosen += $pool[$i]; $total += $pool[$i].Length; $pool.RemoveAt($i)
    }
    $codes = [ordered]@{}
    $words = 'HERON', 'KESTREL', 'PLOVER', 'OSPREY', 'MERLIN', 'CURLEW', 'GANNET', 'SISKIN', 'DUNLIN', 'FULMAR'
    $plant = @{}
    for ($k = 0; $k -lt 5; $k++) {
        $idx = [math]::Min($chosen.Count - 1, [int][math]::Floor($chosen.Count * (0.1 + 0.2 * $k)))
        if ($Variant -eq 'quiet') {
            # Quiet facts go in a .py file, where an assignment is unremarkable: the nearest one at or after the
            # target depth, else before it.
            # A .py file not already holding a fact: two in one file read as one garbled line before the list fix
            # below, and the model rightly answered unknown [OBSERVED 2026-11-23, Inkling quiet 200K, 3/5].
            $py_idx = @((0..($chosen.Count - 1)) | Where-Object { $chosen[$_].Extension -eq '.py' -and -not $plant.ContainsKey($_) } | Sort-Object { if ($_ -ge $idx) { $_ - $idx } else { 10000 + $idx - $_ } })
            if ($py_idx) { $idx = $py_idx[0] }
            $code = [string]$Rng.Next(1000, 100000)
            $line = "$($Keys[$k]) = $code"
        } else {
            $code = '{0:D4}-{1}' -f $Rng.Next(10000), $words[$Rng.Next($words.Count)]
            $line = "# Depot note: the gate code for the $($Keys[$k]) depot is $code."
        }
        $codes[$Keys[$k]] = $code
        # Several notes can share a file when the fixture is small; collect them rather than overwrite
        # [OBSERVED 2026-11-23: a 2-file smoke test kept 2 of 5 notes].
        # A List, not @(...) + $line: PowerShell unwraps a one-element array to a string and then concatenates.
        if (-not $plant.ContainsKey($idx)) { $plant[$idx] = [System.Collections.Generic.List[string]]::new() }
        $plant[$idx].Add($line)
    }
    $list = @()
    for ($j = 0; $j -lt $chosen.Count; $j++) {
        $rel = ('f{0:D3}_' -f $j) + $chosen[$j].Name
        $text = [System.IO.File]::ReadAllText($chosen[$j].FullName) -replace "`r`n", "`n"
        if ($plant.ContainsKey($j)) {
            $nl = $text.IndexOf("`n", [int]($text.Length / 2))
            if ($nl -lt 0) { $nl = $text.Length }
            # Indent like the line that follows, so the planted line sits in the code like its neighbours.
            $next = $text.Substring([math]::Min($nl + 1, $text.Length)) -split "`n", 2 | Select-Object -First 1
            $indent = if ($Variant -eq 'quiet') { [regex]::Match([string]$next, '^[ \t]*').Value } else { '' }
            $text = $text.Substring(0, $nl) + "`n" + (($plant[$j] | ForEach-Object { $indent + $_ }) -join "`n") + $text.Substring($nl)
        }
        [System.IO.File]::WriteAllText((Join-Path $Dir $rel), $text, [System.Text.UTF8Encoding]::new($false))
        $list += $rel
    }
    [System.IO.File]::WriteAllText((Join-Path $Dir 'FILES.txt'), (($list -join "`n") + "`n"))
    Push-Location $Dir
    git init -q 2>$null; git config core.autocrlf false; git add -A 2>$null
    git -c user.email=probe@local -c user.name=probe commit -qm fixture 2>$null
    Pop-Location
    [PSCustomObject]@{ Codes = $codes; Files = $list.Count; Chars = $total }
}

function Invoke-Claude {
    # One `claude -p` call with a timeout; returns $true if it finished in time.
    # Why: Start-Process because Start-Job is refused under some application-control policies (probe-agent.ps1);
    # it strips double quotes, so prompts here have none and the caller checks. In: argument list, log path.
    param([string[]]$ArgList, [string]$Log, [int]$Timeout)
    $quoted = $ArgList | ForEach-Object { if ($_.Contains('"')) { throw "argument contains a double quote: $_" }; '"' + $_ + '"' }
    $cmd = Get-Command claude -ErrorAction Stop
    $file, $argv = switch -Wildcard ($cmd.Source) {
        '*.ps1' { 'pwsh', (@('-NoProfile', '-File', $cmd.Source) + $quoted) }
        '*.cmd' { 'cmd.exe', (@('/c', $cmd.Source) + $quoted) }
        default { $cmd.Source, $quoted }
    }
    $stdin = Join-Path $WorkDir '.probe-stdin'
    Set-Content -Path $stdin -Value '' -NoNewline
    $proc = Start-Process -FilePath $file -ArgumentList $argv -WorkingDirectory $WorkDir -NoNewWindow -PassThru `
        -RedirectStandardInput $stdin -RedirectStandardOutput $Log -RedirectStandardError "$Log.err"
    Wait-Process -Id $proc.Id -Timeout $Timeout -ErrorAction SilentlyContinue
    if (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue) {
        taskkill /T /F /PID $proc.Id *> $null
        return $false
    }
    return $true
}

function Read-WindowStream {
    # Facts from a stream-json transcript: Read calls (distinct files), compactions, the final reply.
    # Why: "done 40" from the model is a claim; the Read calls are what it did. A compaction is the event that
    # decides this test, so it is counted from the transcript, not inferred from the score.
    # In: log path. Out: object; Compactions counts system events whose subtype names compaction.
    param([string]$Log)
    $reads = @{}
    $tools = 0
    $compactions = 0
    $result = $null
    foreach ($line in (Get-Content $Log -ErrorAction SilentlyContinue)) {
        if (-not $line.StartsWith('{')) { continue }
        $e = $line | ConvertFrom-Json -ErrorAction SilentlyContinue
        if ($null -eq $e) { continue }
        if ($e.type -eq 'system' -and $e.PSObject.Properties.Name -contains 'subtype' -and $e.subtype -match 'compact') { $compactions++ }
        if ($e.type -eq 'assistant' -and $e.message.content) {
            foreach ($b in $e.message.content) {
                if ($b.type -eq 'tool_use') {
                    $tools++
                    if ($b.name -eq 'Read' -and $b.input.PSObject.Properties.Name -contains 'file_path') {
                        $name = [System.IO.Path]::GetFileName($b.input.file_path)
                        if ($name -ne 'FILES.txt') { $reads[$name] = 1 }
                    }
                }
            }
        }
        if ($e.type -eq 'result') { $result = $e }
    }
    [PSCustomObject]@{
        Tools = $tools; FilesRead = $reads.Count; Compactions = $compactions; GotResult = ($null -ne $result)
        Text = $(if ($null -ne $result -and $result.PSObject.Properties.Name -contains 'result') { [string]$result.result } else { '' })
        IsError = $(if ($null -ne $result -and $result.PSObject.Properties.Name -contains 'is_error') { [bool]$result.is_error } else { $true })
    }
}

# --- run -------------------------------------------------------------------
$files = @()
foreach ($root in ($Corpus -split ',')) {
    if (-not (Test-Path $root)) { Write-Host "ERROR: corpus $root not found" -ForegroundColor Red; exit 2 }
    $files += @(Get-CorpusFiles -Root (Resolve-Path $root).Path)
}
$settings_file = "$WorkDir.settings.json"
@{
    env = @{
        ANTHROPIC_BASE_URL             = $BaseUrl
        ANTHROPIC_AUTH_TOKEN           = 'local'
        ANTHROPIC_API_KEY              = ''
        ANTHROPIC_MODEL                = $Model
        ANTHROPIC_DEFAULT_OPUS_MODEL   = $Model
        ANTHROPIC_DEFAULT_SONNET_MODEL = $Model
        ANTHROPIC_DEFAULT_HAIKU_MODEL  = $Model
        CLAUDE_CODE_SUBAGENT_MODEL     = 'haiku'
        # The window Claude Code compacts against; for an unrecognized model id it applies on its own
        # [DOCUMENTED code.claude.com/docs/en/env-vars, v2.1.324+].
        CLAUDE_CODE_MAX_CONTEXT_TOKENS = "$ContextTokens"
        # A cold prefill of 270K tokens on the Mac sends its first byte, headers included, after ~10 min, and
        # Claude Code gave up at 5m0s and retried (Ollama logged each dropped request as 500 at ~5m; the same prompt
        # from python answered 200 in 10m10s) [OBSERVED 2026-11-24]. API_TIMEOUT_MS alone did not help; the stream
        # has its own first-byte and idle limits (names from the claude 2.1.330 binary's help text
        # [INFERRED, undocumented]). One hour each, matching -TimeoutSec's default.
        API_TIMEOUT_MS                      = '3600000'
        CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS = '3600000'
        CLAUDE_STREAM_IDLE_TIMEOUT_MS       = '3600000'
        API_FORCE_IDLE_TIMEOUT              = '0'
    }
    model = $Model
} | ConvertTo-Json -Depth 5 | Set-Content -Path $settings_file -Encoding utf8

$keep_dir = Join-Path $PSScriptRoot 'results' 'window-probe'
New-Item -ItemType Directory -Path $keep_dir -Force | Out-Null
$jsonl = Join-Path $PSScriptRoot 'results' "window-probe-$Label.jsonl"
$read_prompt = 'FILES.txt lists files in this directory. Read every one of them completely, in the order listed, with the Read tool, one file per call. Do not use any other tool, do not skip or skim a file. Questions about details anywhere in these files come later. When you have read them all, reply only: done N, where N is the number of files you read.'
$recall_prompt = if ($Variant -eq 'quiet') {
    "Do not use any tool. Answer from the files you read in this session. Some of them assign an integer to each of these names: $($Keys -join ', '). Give the value assigned to each. One line per name, NAME: VALUE. Write unknown if you do not have it."
} else {
    "Do not use any tool. Answer from the files you read in this session. Some of them contain a depot note with a gate code. Give the gate code for each of these depots: $($Keys -join ', '). One line per depot, City: CODE. Write unknown if you do not have it."
}

Write-Host "=== window probe: $Label ($Model at $BaseUrl, Claude Code told $ContextTokens tokens) ===" -ForegroundColor Cyan
Write-Host "  corpus: $($files.Count) files; PASS per size = 5/5 codes recalled with tools disabled" -ForegroundColor DarkGray
foreach ($budget in ($Chars -split ',' | ForEach-Object { [int]$_ })) {
    # Seeded per size, so a size gets the same files and codes whatever other sizes a run includes.
    $fx = New-WindowFixture -Dir $WorkDir -Files $files -Budget $budget -Rng ([System.Random]::new($Seed + $budget))
    $session = [guid]::NewGuid().ToString()
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $base = Join-Path $keep_dir "$stamp-$Label-$budget"
    $t0 = Get-Date
    $ok1 = Invoke-Claude -Log "$base-read.log" -Timeout $TimeoutSec -ArgList @(
        '-p', $read_prompt, '--settings', $settings_file, '--session-id', $session,
        '--output-format', 'stream-json', '--verbose', '--tools', 'Read', '--allowedTools', 'Read')
    $t1 = Get-Date
    $ok2 = Invoke-Claude -Log "$base-recall.log" -Timeout 900 -ArgList @(
        '-p', $recall_prompt, '--settings', $settings_file, '--resume', $session,
        '--output-format', 'stream-json', '--verbose', '--tools', '', '--disallowedTools', 'Read,Grep,Glob,Bash,Edit,Write,Agent')
    $t2 = Get-Date
    $s1 = Read-WindowStream -Log "$base-read.log"
    $s2 = Read-WindowStream -Log "$base-recall.log"
    $found = @()
    foreach ($key in $Keys) {
        $line = @($s2.Text -split "`n" | Where-Object { $_ -match [regex]::Escape($key) }) | Select-Object -First 1
        # Whole-token match, so 4821 does not count inside 48213.
        if ($line -and $line -match ('(?<![\w-])' + [regex]::Escape($fx.Codes[$key]) + '(?![\w-])')) { $found += $key }
    }
    $verdict = if (-not $ok1) { 'TIMEOUT_READ' } elseif (-not $ok2) { 'TIMEOUT_RECALL' } elseif ($s2.Tools -gt 0) { 'USED_TOOLS' } elseif ($found.Count -eq 5) { 'PASS' } else { "RECALL_$($found.Count)of5" }
    $color = if ($verdict -eq 'PASS') { 'Green' } else { 'Red' }
    Write-Host ('  {0,8} chars {1,3} files: {2,-14} read {3}/{1} files, {4} compactions, {5:N0}s + {6:N0}s' -f $budget, $fx.Files, $verdict, $s1.FilesRead, ($s1.Compactions + $s2.Compactions), ($t1 - $t0).TotalSeconds, ($t2 - $t1).TotalSeconds) -ForegroundColor $color
    [PSCustomObject]@{
        when = $stamp; label = $Label; variant = $Variant; model = $Model; context_told = $ContextTokens; chars = $fx.Chars; files = $fx.Files
        files_read = $s1.FilesRead; read_tools = $s1.Tools; read_reply = $s1.Text; compactions_read = $s1.Compactions
        compactions_recall = $s2.Compactions; recall_tools = $s2.Tools; recall_error = $s2.IsError
        codes = $fx.Codes; found = $found; verdict = $verdict; answer = $s2.Text
        read_seconds = [int]($t1 - $t0).TotalSeconds; recall_seconds = [int]($t2 - $t1).TotalSeconds; log = $base
    } | ConvertTo-Json -Depth 5 -Compress | Add-Content -Path $jsonl -Encoding utf8
}
Remove-Item -Force $settings_file -ErrorAction SilentlyContinue
