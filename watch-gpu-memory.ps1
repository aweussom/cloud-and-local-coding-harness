#requires -Version 7.0
<#
Log one GPU adapter's dedicated and shared memory, and the machine's free RAM, every few seconds.

Why: on the B60 prefill slows with depth (replay-prefill.py). If the KV cache spills out of VRAM, Windows shows it as
"Shared Usage" rising on the adapter while "Dedicated Usage" sits at the card's limit, and free RAM falls by the same
amount. A flat shared line during a slow prefill rules the spill out.

    .\watch-gpu-memory.ps1 -Out results\trace\gpu-memory.csv -Seconds 2 -Minutes 60

In: the output file, the interval, how long to run. Out: a CSV with one row per sample: time, dedicated_gb and
shared_gb of the adapter with the most dedicated memory in use at start (the one holding the model), free_ram_gb,
pages_per_sec. Runs until the time is up; stop it by killing the process.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Out,
    [int] $Seconds = 2,
    [int] $Minutes = 60
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$first = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage').CounterSamples | Sort-Object CookedValue -Descending | Select-Object -First 1
$adapter = $first.InstanceName
$paths = "\GPU Adapter Memory($adapter)\Dedicated Usage", "\GPU Adapter Memory($adapter)\Shared Usage"
# Free RAM and paging come from CIM: Get-Counter '\Memory\...' fails with c0000bb8 on this box [OBSERVED 2026-11-27].
Set-Content -Path $Out -Value "time,dedicated_gb,shared_gb,free_ram_gb,pages_per_sec  # adapter $adapter" -Encoding utf8

$until = (Get-Date).AddMinutes($Minutes)
while ((Get-Date) -lt $until) {
    $s = (Get-Counter $paths).CounterSamples
    $ram = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory
    # Invariant culture: this box formats decimals with a comma, which would break the CSV.
    $line = [string]::Format([cultureinfo]::InvariantCulture, '{0:HH:mm:ss},{1:f2},{2:f2},{3:f2},{4:f0}', (Get-Date),
        ($s[0].CookedValue / 1GB), ($s[1].CookedValue / 1GB), ($ram.AvailableBytes / 1GB), $ram.PagesPersec)
    Add-Content -Path $Out -Value $line -Encoding utf8
    Start-Sleep -Seconds $Seconds
}
