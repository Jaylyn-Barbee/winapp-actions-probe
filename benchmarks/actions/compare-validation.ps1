#Requires -Version 7.4
<#
.SYNOPSIS
    Compares checker validation on GitHub-hosted runners (benchmark-validate.yml) with the same validation on a box.
.DESCRIPTION
    For each scenario and mode (solve, break, noop) prints the box result, the hosted result, whether each is what the
    mode expects (solve: pass; break: fail or partial; noop: fail), whether the two lanes agree, and for a disagreement
    the individual checks whose status differs. A later box rerun of a harness error replaces it.
.PARAMETER Hosted
    Folder holding the downloaded check-* artifacts (each with runs.jsonl).
.PARAMETER Box
    The box's validation result zips (each with runs.jsonl), oldest first.
.EXAMPLE
    pwsh benchmarks\actions\compare-validation.ps1 -Hosted .\validate-run -Box .\box-1-validate-w1.zip, .\box-1-validate-w1-rerun.zip -Json out.json
#>
# Named arguments only: a second -Box path must never bind to -Json and overwrite a result file.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$Hosted,
    [Parameter(Mandatory)][string[]]$Box,
    # The box's validation report (.md) for a rerun whose zip isn't available: its "  -> OK: solve (expected pass, got pass)" lines.
    [string[]]$BoxReport,
    [string]$Json
)
$ErrorActionPreference = 'Stop'
if ($Json -and [IO.Path]::GetExtension($Json) -ne '.json') { throw "-Json must name a .json file, not '$Json'." }
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Read-Rows([string]$Text) { @($Text -split "`n" | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }) }
function Test-Expected($Mode, $Status) {
    switch ($Mode) { 'solve' { $Status -eq 'pass' } 'break' { $Status -in 'fail', 'partial' } 'noop' { $Status -eq 'fail' } }
}

$boxRows = @{}
foreach ($zipPath in $Box) {
    $zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $zipPath).Path)
    try {
        $e = $zip.Entries | Where-Object FullName -eq 'runs.jsonl'
        if (-not $e) { throw "$zipPath has no runs.jsonl." }
        $reader = [IO.StreamReader]::new($e.Open()); $text = $reader.ReadToEnd(); $reader.Dispose()
    }
    finally { $zip.Dispose() }
    foreach ($r in Read-Rows $text) {
        $key = "$($r.task)|$($r.mode)"
        if (-not $boxRows.ContainsKey($key) -or $boxRows[$key].taskStatus -eq 'harness_error') { $boxRows[$key] = $r }
    }
}

foreach ($md in $BoxReport) {
    $current = $null
    foreach ($line in Get-Content $md) {
        if ($line -match '^\[\d+/\d+\]\s+\d+-(.+)-cli-only-(solve|break|noop)-\d+') { $current = @{ task = $Matches[1]; mode = $Matches[2] }; continue }
        if ($current -and $line -match 'got (\w+)\)') {
            $key = "$($current.task)|$($current.mode)"
            if (-not $boxRows.ContainsKey($key) -or $boxRows[$key].taskStatus -eq 'harness_error') {
                $boxRows[$key] = [pscustomobject]@{ task = $current.task; mode = $current.mode; taskStatus = $Matches[1]; checks = @(); error = $null; source = (Split-Path $md -Leaf) }
            }
            $current = $null
        }
    }
}
$hostedRows = @{}; $images = @{}
foreach ($f in Get-ChildItem $Hosted -Recurse -Filter runs.jsonl) {
    foreach ($r in Read-Rows (Get-Content -Raw $f.FullName)) { $hostedRows["$($r.task)|$($r.mode)"] = $r }
    $runner = Join-Path $f.DirectoryName 'runner.json'
    if (Test-Path $runner) { $i = Get-Content -Raw $runner | ConvertFrom-Json; $images["$($i.imageOS) $($i.imageVersion)"] = 1 + [int]$images["$($i.imageOS) $($i.imageVersion)"] }
}
# A hosted job that died before writing runs.jsonl still has its artifact folder (runner.json only).
foreach ($d in Get-ChildItem $Hosted -Directory -Filter 'check-*') {
    if (-not (Get-ChildItem $d.FullName -Recurse -Filter runs.jsonl)) {
        if ($d.Name -match '^check-(.+)-(solve|break|noop)$') { $hostedRows["$($Matches[1])|$($Matches[2])"] = [pscustomobject]@{ task = $Matches[1]; mode = $Matches[2]; taskStatus = 'no result'; checks = @(); error = 'the job wrote no runs.jsonl' } }
    }
}

$keys = @($boxRows.Keys) + @($hostedRows.Keys) | Sort-Object -Unique
$table = foreach ($k in $keys) {
    $task, $mode = $k -split '\|'
    $b = $boxRows[$k]; $h = $hostedRows[$k]
    $bs = $b ? $b.taskStatus : 'not run'; $hs = $h ? $h.taskStatus : 'not run'
    $diff = @()
    if ($b -and $h -and $bs -ne $hs) {
        $bc = @{}; foreach ($c in @($b.checks)) { $bc[$c.id] = $c.passed }
        foreach ($c in @($h.checks)) { if ($bc[$c.id] -ne $c.passed) { $diff += "$($c.id): box $(if ($bc.ContainsKey($c.id)) { $bc[$c.id] ? 'passed' : 'failed' } else { 'absent' }), hosted $($c.passed ? 'passed' : 'failed')" } }
    }
    [pscustomobject]@{
        task = $task; mode = $mode; box = $bs; hosted = $hs
        boxExpected = [bool](Test-Expected $mode $bs); hostedExpected = [bool](Test-Expected $mode $hs)
        agree = ($bs -eq $hs) -or ((Test-Expected $mode $bs) -and (Test-Expected $mode $hs))
        hostedError = $h ? "$($h.error)" : $null; differingChecks = $diff
    }
}
$table = @($table)
$both = @($table | Where-Object { $_.box -ne 'not run' -and $_.hosted -ne 'not run' })
$summary = [ordered]@{
    checkers = $table.Count; compared = $both.Count
    agree = @($both | Where-Object agree).Count
    sameStatus = @($both | Where-Object { $_.box -eq $_.hosted }).Count
    boxAsExpected = @($table | Where-Object boxExpected).Count
    hostedAsExpected = @($table | Where-Object hostedExpected).Count
    hostedHarnessErrors = @($table | Where-Object { $_.hosted -in 'harness_error', 'no result' }).Count
    runnerImages = $images
}
$table | Format-Table task, mode, box, hosted, agree, hostedError -AutoSize | Out-String -Width 220 | Write-Host
foreach ($r in $table | Where-Object { -not $_.agree }) { Write-Host "$($r.task) $($r.mode): $($r.differingChecks -join '; ') $($r.hostedError)" }
[pscustomobject]$summary | Format-List | Out-String | Write-Host
if ($Json) { [ordered]@{ summary = $summary; rows = $table } | ConvertTo-Json -Depth 6 | Set-Content $Json -Encoding utf8NoBOM }
