#Requires -Version 7.4
<#
.SYNOPSIS
    Summarizes a pilot run of skill-scenario trials (for example the concurrency test): per scenario and setup, how many
    trials were valid and passed, credits and agent minutes; the total credits; and every line in the trials' logs that
    mentions a rate limit, HTTP 429, throttling or a retry-after.
.PARAMETER From
    Folder holding the run's downloaded trial-* artifacts.
.EXAMPLE
    pwsh benchmarks\actions\summarize-tasks-run.ps1 -From .\conc-48328565617 -Json conc.json
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$From,
    [string]$Json
)
$ErrorActionPreference = 'Stop'
if ($Json -and [IO.Path]::GetExtension($Json) -ne '.json') { throw "-Json must name a .json file, not '$Json'." }

# One trial file per artifact: the last attempt in trials\skill-scenarios (the package\ copy is the same file).
$trials = foreach ($a in Get-ChildItem $From -Directory) {
    $f = Get-ChildItem $a.FullName -Recurse -Filter *.json | Where-Object { $_.FullName -match '\\trials\\skill-scenarios\\' -and $_.FullName -notmatch '\\package\\' } |
        ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json } | Sort-Object attempt | Select-Object -Last 1
    if ($f) { $f }
}
$trials = @($trials)
$rows = $trials | Group-Object scenario, setup | ForEach-Object {
    $g = @($_.Group); $valid = @($g | Where-Object outcome -eq 'valid')
    [pscustomobject]@{
        scenario = $g[0].scenario; setup = $g[0].setup; trials = $g.Count; valid = $valid.Count; passed = @($valid | Where-Object passed).Count
        creditsPerTrial = [Math]::Round((($g | ForEach-Object { $_.usage.nanoAiu / 1e9 }) | Measure-Object -Average).Average, 2)
        agentMinPerTrial = [Math]::Round((($g | ForEach-Object { $_.usage.wallClockMs / 60000 }) | Measure-Object -Average).Average, 1)
    }
} | Sort-Object scenario, setup

$pattern = '(?i)rate.?limit|(status|http|code)\W{0,3}429\b|\b429 too many|too many requests|throttl|retry-after|quota exceeded'
$hits = @(Get-ChildItem $From -Recurse -File | Where-Object { $_.Extension -in '.log', '.txt', '.jsonl', '.json', '.out', '.err' } |
        Select-String -Pattern $pattern | ForEach-Object { [pscustomobject]@{ file = $_.Path.Substring($From.Length).TrimStart('\'); line = $_.LineNumber; text = $_.Line.Trim().Substring(0, [Math]::Min(200, $_.Line.Trim().Length)) } })

$summary = [ordered]@{
    trials = $trials.Count; valid = @($trials | Where-Object outcome -eq 'valid').Count; passed = @($trials | Where-Object { $_.outcome -eq 'valid' -and $_.passed }).Count
    outcomes = @($trials | Group-Object outcome | ForEach-Object { "$($_.Name) $($_.Count)" })
    credits = [Math]::Round((($trials | ForEach-Object { $_.usage.nanoAiu / 1e9 }) | Measure-Object -Sum).Sum, 2)
    creditsMaxTrial = [Math]::Round((($trials | ForEach-Object { $_.usage.nanoAiu / 1e9 }) | Measure-Object -Maximum).Maximum, 2)
    rateLimitMentions = $hits.Count
}
$rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
[pscustomobject]$summary | Format-List | Out-String | Write-Host
foreach ($h in $hits | Select-Object -First 20) { Write-Host "$($h.file):$($h.line): $($h.text)" }
if ($Json) { [ordered]@{ summary = $summary; cells = @($rows); rateLimitMentions = $hits } | ConvertTo-Json -Depth 5 | Set-Content $Json -Encoding utf8NoBOM }
