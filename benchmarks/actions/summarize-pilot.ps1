#Requires -Version 7.4
<#
.SYNOPSIS
    Combines the pilot's per-job result zips into one table, and refuses a pilot whose trials ran on different runner
    images or with different versions. Prints markdown; exits 1 when the pilot can't be compared as one run.
.EXAMPLE
    pwsh benchmarks\actions\summarize-pilot.ps1 -From results
#>
param(
    [Parameter(Mandatory)][string]$From,
    # The commit the plugins under test came from (the -Product tag's commit). Empty: not checked.
    [string]$PluginsCommit,
    # Skip the pins check (dry runs, whose stand-in trials record placeholder versions).
    [switch]$NoPinCheck
)
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) "pilot-summary-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
foreach ($z in Get-ChildItem $From -Recurse -Filter *.zip) { Expand-Archive $z.FullName (Join-Path $work $z.BaseName) -Force }
$trials = @(Get-ChildItem $From, $work -Recurse -Filter *.json -File | ForEach-Object {
        try { $t = Get-Content -Raw $_.FullName | ConvertFrom-Json -NoEnumerate } catch { return }
        if ($null -eq $t -or $t -is [array]) { return }
        if ($t.PSObject.Properties['schemaVersion'] -and $t.schemaVersion -eq 2 -and $t.PSObject.Properties['planRow']) { $t }
    } | Group-Object { "$($_.scenario)|$($_.model)|$($_.setup)|$($_.trial)" } | ForEach-Object { $_.Group | Sort-Object attempt -Descending | Select-Object -First 1 } | Sort-Object scenario, model, setup, trial)
if (-not $trials) { Write-Host 'No trial files found.'; exit 1 }

$md = [System.Text.StringBuilder]::new()
[void]$md.AppendLine('| Scenario | Model | Setup | Trial | Outcome | Passed | Credits | Minutes | Runner image |')
[void]$md.AppendLine('|---|---|---|---|---|---|---|---|---|')
foreach ($t in $trials) {
    $cr = $null -ne $t.usage.nanoAiu ? [Math]::Round($t.usage.nanoAiu / 1e9, 1) : ''
    [void]$md.AppendLine("| $($t.scenario) | $($t.model) | $($t.setup) | $($t.trial) | $($t.outcome) | $($t.passed) | $cr | $([Math]::Round($t.usage.wallClockMs / 60000, 1)) | $($t.machine.box) |")
}
[void]$md.AppendLine()
foreach ($g in $trials | Group-Object scenario, model, setup) {
    $valid = @($g.Group | Where-Object outcome -eq 'valid')
    [void]$md.AppendLine("- $($g.Name): $(@($valid | Where-Object passed).Count) of $($valid.Count) valid trials passed ($($g.Count) trials).")
}
$lanes = @($trials | ForEach-Object { $_.machine.box } | Sort-Object -Unique)
$prints = @($trials | ForEach-Object { $_.fingerprint.hash } | Sort-Object -Unique)
# Every version a box run pins (runner-profile.json), as each trial recorded it.
$pins = (Get-Content -Raw (Join-Path $PSScriptRoot '..\runner-profile.json') | ConvertFrom-Json).pins
# The judge run-config.json assigns each agent model, as run.ps1 does.
$judgeCfg = (Get-Content -Raw (Join-Path $PSScriptRoot '..\runner\run-config.json') | ConvertFrom-Json).judge
$want = [ordered]@{ copilotCli = $pins.copilotCli; dotnetSdk = @($pins.dotnetSdks)[0]; windowsSdkBuildTools = $pins.windowsSdkBuildTools }
$pinProblems = @(if (-not $NoPinCheck) { foreach ($t in $trials) {
        foreach ($k in $want.Keys) { if ("$($t.fingerprint.$k)" -ne "$($want[$k])") { "$($t.scenario) $($t.setup) #$($t.trial): $k is $($t.fingerprint.$k), not $($want[$k])" } }
        $rtGap = @(@($pins.PSObject.Properties['dotnetRuntimes']?.Value) | Where-Object { $_ -and $t.machine.PSObject.Properties['dotnetRuntimes'] -and $_ -notin @($t.machine.dotnetRuntimes) })
        if ($rtGap) { "$($t.scenario) $($t.setup) #$($t.trial): .NET desktop runtime $($rtGap -join ', ') missing" }
        if ($PluginsCommit -and "$($t.fingerprint.plugins.winapp)" -ne $PluginsCommit) { "$($t.scenario) $($t.setup) #$($t.trial): plugins from $($t.fingerprint.plugins.winapp), not $PluginsCommit" }
        $judge = $judgeCfg.byAgentModel.PSObject.Properties[$t.model]?.Value ?? $judgeCfg.default
        if ($t.PSObject.Properties['judge'] -and "$($t.judge.model)" -ne $judge) { "$($t.scenario) $($t.setup) #$($t.trial): judged by $($t.judge.model), not $judge" }
    } })
$problems = @(
    if ($pinProblems) { "Versions differ from a box run's pins: $($pinProblems -join '; ')." }
    if ($lanes.Count -gt 1) { "Trials ran on $($lanes.Count) runner images ($($lanes -join ', ')). One run must use one image; start a new run." }
    if ($prints.Count -gt 1) { "Trials have $($prints.Count) different version fingerprints. One run must use one set of versions." }
)
[void]$md.AppendLine()
[void]$md.AppendLine($problems ? "**Not comparable as one run:** $($problems -join ' ')" : "All $($trials.Count) trials ran on $($lanes[0]) with one set of versions.")
$text = $md.ToString()
if ($env:GITHUB_STEP_SUMMARY) { $text | Add-Content $env:GITHUB_STEP_SUMMARY }
$text
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
if ($problems) { exit 1 }
