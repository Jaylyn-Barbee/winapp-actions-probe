#Requires -Version 7.4
<#
.SYNOPSIS
    Compares the same app-builds cells run on two lanes (for example GitHub-hosted runners and a Dev Box): per cell, pass
    rate, score, requirements, quality checks, design, minutes and credits per trial; per check, how often each lane
    passed it; and the judge's reasons for every failed requirement, so a failure can be traced to the machine.
    Prints markdown. Every number comes from the trial files; nothing is typed by hand.
.DESCRIPTION
    Each lane folder can hold shard zips (from run.ps1), run folders (C:\winapp-bench\runs\...), or both. Trials come
    from each attempt's trial.v2.json, keeping the last attempt of every plan row; the 0-100 score and the judge's
    reasons come from the harness's results.json in the same attempt folder (zips alone don't have it).
.EXAMPLE
    pwsh benchmarks\actions\compare-lanes.ps1 -Lane @{ name = 'GitHub-hosted'; path = 'results' }, @{ name = 'Dev Box'; path = 'box' }
#>
param([Parameter(Mandatory)][hashtable[]]$Lane)
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) "compare-lanes-$PID"
$script:spent = @{}

function Get-EventCredits([string]$Dir, [string]$Filter) {
    # Credits from each model call's usage record (copilotUsage.totalNanoAiu). For the agent's build session this equals
    # the trial file's usage.nanoAiu; for the judge's validation session it's the only record of what judging cost.
    $files = @(Get-ChildItem $Dir -Recurse -Filter $Filter -File -ErrorAction SilentlyContinue)
    if (-not $files) { return $null }
    $sum = 0.0
    foreach ($f in $files) { foreach ($line in [IO.File]::ReadLines($f.FullName)) {
            if ($line -notlike '*"assistant.usage"*') { continue }
            try { $e = $line | ConvertFrom-Json } catch { continue }
            if ($e.type -eq 'assistant.usage') { $sum += [double]($e.data.copilotUsage.totalNanoAiu ?? 0) }
        } }
    [Math]::Round($sum / 1e9, 2)
}

function Read-Lane([string]$Path, [string]$Name) {
    $dir = Join-Path $work ($Name -replace '[^\w-]', '_')
    New-Item -ItemType Directory -Force $dir | Out-Null
    foreach ($z in Get-ChildItem $Path -Recurse -Filter *.zip -File) { Expand-Archive $z.FullName (Join-Path $dir $z.BaseName) -Force }
    $roots = @($Path, $dir)
    $byKey = @{}
    # Attempt folders first (they have results.json), then final trial files for anything only a zip had.
    foreach ($f in Get-ChildItem $roots -Recurse -Filter trial.v2.json -File) {
        $t = Get-Content -Raw $f.FullName | ConvertFrom-Json
        $res = Get-ChildItem $f.DirectoryName -Recurse -Filter results.json -File | Where-Object {
            $rel = [IO.Path]::GetRelativePath($f.DirectoryName, $_.DirectoryName)
            ($rel -split '[\\/]').Count -eq 2 -and $rel -notmatch '(^|[\\/])(app|\.attempts)([\\/]|$)' } | Select-Object -First 1
        $key = "$($t.scenario)|$($t.model)|$($t.setup)|$($t.trial)"
        $judgeCr = Get-EventCredits $f.DirectoryName 'validation-events.jsonl'; $agentCr = Get-EventCredits $f.DirectoryName 'build-events.jsonl'
        $script:spent[$Name] = [double]($script:spent[$Name] ?? 0) + [double]($agentCr ?? 0) + [double]($judgeCr ?? 0)
        if (-not $byKey.ContainsKey($key) -or $byKey[$key].t.attempt -lt $t.attempt) { $byKey[$key] = @{ t = $t; r = ($res ? (Get-Content -Raw $res.FullName | ConvertFrom-Json) : $null); judge = $judgeCr } }
    }
    foreach ($f in Get-ChildItem $roots -Recurse -Filter *.json -File | Where-Object { $_.Directory.Name -ne 'package' -and $_.Name -ne 'trial.v2.json' }) {
        try { $t = Get-Content -Raw $f.FullName | ConvertFrom-Json -NoEnumerate } catch { continue }
        if ($null -eq $t -or $t -is [array]) { continue }
        if (-not ($t.PSObject.Properties['schemaVersion'] -and $t.schemaVersion -eq 2 -and $t.PSObject.Properties['planRow'])) { continue }
        $key = "$($t.scenario)|$($t.model)|$($t.setup)|$($t.trial)"
        if ($byKey.ContainsKey($key)) { continue }
        # A trial file from a shard zip: its scores and judge log are in the run folder's attempt folder, when that was exported too.
        $ad = Get-ChildItem $roots -Recurse -Directory -Filter "row-$($t.planRow)-$($t.attempt)" -ErrorAction SilentlyContinue | Select-Object -First 1
        $res = $ad ? (Get-ChildItem $ad.FullName -Recurse -Filter results.json -File | Where-Object { $_.FullName -notmatch '[\\/](app|\.attempts)[\\/]' } | Select-Object -First 1) : $null
        $judgeCr = $ad ? (Get-EventCredits $ad.FullName 'validation-events.jsonl') : $null
        $agentCr = $ad ? (Get-EventCredits $ad.FullName 'build-events.jsonl') : $null
        $script:spent[$Name] = [double]($script:spent[$Name] ?? 0) + [double]($agentCr ?? ($null -ne $t.usage.nanoAiu ? $t.usage.nanoAiu / 1e9 : 0)) + [double]($judgeCr ?? 0)
        $byKey[$key] = @{ t = $t; r = ($res ? (Get-Content -Raw $res.FullName | ConvertFrom-Json) : $null); judge = $judgeCr }
    }
    foreach ($e in $byKey.Values) {
        $t = $e.t; $r = $e.r
        $req = @($t.checks | Where-Object { $_.id -like 'requirement-*' })
        $qual = @($t.checks | Where-Object { $_.kind -eq 'improvement' -and $_.id -notlike 'requirement-*' })
        [pscustomobject]@{
            lane = $Name; scenario = $t.scenario; model = $t.model; setup = $t.setup; trial = $t.trial; attempt = $t.attempt
            outcome = $t.outcome; passed = [bool]$t.passed; valid = ($t.outcome -eq 'valid')
            score = $r ? $r.metrics.score : $null
            reqMet = @($req | Where-Object passed).Count; reqTotal = $req.Count
            qualMet = @($qual | Where-Object passed).Count; qualTotal = $qual.Count
            design = $t.PSObject.Properties['judge'] ? $t.judge.designScore : $null
            minutes = [Math]::Round($t.usage.wallClockMs / 60000, 2)
            credits = $null -ne $t.usage.nanoAiu ? [Math]::Round($t.usage.nanoAiu / 1e9, 2) : $null
            judgeCredits = $e.judge
            checks = $t.checks; failedReqs = @($r ? @($r.metrics.requirements | Where-Object { $_.status -eq 'fail' }) : @())
            machine = $t.machine; fingerprint = $t.fingerprint; error = $t.PSObject.Properties['error'] ? $t.error : $null
        }
    }
}

function Avg($v) { $v = @($v | Where-Object { $null -ne $_ }); if ($v.Count) { [Math]::Round(($v | Measure-Object -Average).Average, 1) } else { '–' } }
function Pct($a, $b) { if ($b) { "$([Math]::Round(100 * $a / $b))%" } else { '–' } }

try {
    $all = @(foreach ($l in $Lane) { Read-Lane $l.path $l.name })
    $names = @($Lane | ForEach-Object name)
    $o = [System.Text.StringBuilder]::new()
    [void]$o.AppendLine('**Machines and versions**')
    [void]$o.AppendLine()
    [void]$o.AppendLine('| Lane | Trials | Machine | CPU | Cores | Memory (GB) | Windows build | Copilot CLI | .NET | Build Tools | winapp | Plugins commit |')
    [void]$o.AppendLine('|---|---|---|---|---|---|---|---|---|---|---|---|')
    foreach ($n in $names) {
        $g = @($all | Where-Object lane -eq $n); if (-not $g) { [void]$o.AppendLine("| $n | 0 | | | | | | | | | | |"); continue }
        $u = { param($sel) (@($g | ForEach-Object $sel | Where-Object { $_ } | Sort-Object -Unique) -join ', ') }
        $f = $g[0].fingerprint
        [void]$o.AppendLine("| $n | $($g.Count) | $(& $u { $_.machine.box }) | $(& $u { $_.machine.cpu }) | $(& $u { $_.machine.cores }) | $(& $u { $_.machine.memoryGb }) | $(& $u { $_.machine.osBuild }) | $(& $u { $_.fingerprint.copilotCli }) | $(& $u { $_.fingerprint.dotnetSdk }) | $(& $u { $_.fingerprint.windowsSdkBuildTools }) | $(& $u { $_.fingerprint.winappVersion }) | $(& $u { "$($_.fingerprint.plugins.winapp)".Substring(0, [Math]::Min(10, "$($_.fingerprint.plugins.winapp)".Length)) }) |")
    }
    [void]$o.AppendLine()
    [void]$o.AppendLine('**Per cell** (means over valid trials; a harness error is counted but never scored)')
    [void]$o.AppendLine()
    [void]$o.AppendLine('| Scenario | Model | Setup | Lane | Trials | Valid | Harness errors | Passed (working app) | Score | Requirements met | Quality checks passed | Design | Minutes per trial | Agent credits per trial | Judge credits per trial |')
    [void]$o.AppendLine('|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|')
    foreach ($cell in $all | Group-Object scenario, model, setup | Sort-Object Name) {
        foreach ($n in $names) {
            $g = @($cell.Group | Where-Object lane -eq $n); $v = @($g | Where-Object valid)
            $f = $cell.Group[0]
            [void]$o.AppendLine("| $($f.scenario) | $($f.model) | $($f.setup) | $n | $($g.Count) | $($v.Count) | $(@($g | Where-Object outcome -eq 'harness-error').Count) | $(@($v | Where-Object passed).Count) of $($v.Count) | $(Avg ($v | ForEach-Object score)) | $(Pct (($v | Measure-Object reqMet -Sum).Sum) (($v | Measure-Object reqTotal -Sum).Sum)) | $(Pct (($v | Measure-Object qualMet -Sum).Sum) (($v | Measure-Object qualTotal -Sum).Sum)) | $(Avg ($v | ForEach-Object design)) | $(Avg ($v | ForEach-Object minutes)) | $(Avg ($v | ForEach-Object credits)) | $(Avg ($v | ForEach-Object judgeCredits)) |")
        }
    }
    [void]$o.AppendLine()
    [void]$o.AppendLine('**All cells together**')
    [void]$o.AppendLine()
    [void]$o.AppendLine('| Lane | Valid trials | Passed | Score | Requirements met | Quality checks passed | Minutes per trial | Agent credits per trial | Judge credits per trial | Spent, every attempt, agent and judge |')
    [void]$o.AppendLine('|---|---|---|---|---|---|---|---|---|---|')
    foreach ($n in $names) {
        $v = @($all | Where-Object { $_.lane -eq $n -and $_.valid })
        [void]$o.AppendLine("| $n | $($v.Count) | $(@($v | Where-Object passed).Count) | $(Avg ($v | ForEach-Object score)) | $(Pct (($v | Measure-Object reqMet -Sum).Sum) (($v | Measure-Object reqTotal -Sum).Sum)) | $(Pct (($v | Measure-Object qualMet -Sum).Sum) (($v | Measure-Object qualTotal -Sum).Sum)) | $(Avg ($v | ForEach-Object minutes)) | $(Avg ($v | ForEach-Object credits)) | $(Avg ($v | ForEach-Object judgeCredits)) | $([Math]::Round([double]($script:spent[$n] ?? 0), 1)) |")
    }
    [void]$o.AppendLine()
    [void]$o.AppendLine('**Time** (run.ps1''s own shard timing: from its start to its zip, excluding runner setup and any wait before it started)')
    [void]$o.AppendLine()
    [void]$o.AppendLine('| Lane | Shards | Started (UTC, first shard) | Longest shard (min) | All shards added up (min) | Paused (min) |')
    [void]$o.AppendLine('|---|---|---|---|---|---|')
    foreach ($l in $Lane) {
        $dir = Join-Path $work ($l.name -replace '[^\w-]', '_')
        $ms = @(Get-ChildItem $l.path, $dir -Recurse -Filter shard-manifest.json -File -ErrorAction SilentlyContinue | Where-Object { $_.Directory.Name -ne 'package' } |
                ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json } | Where-Object { $_.PSObject.Properties['timing'] } | Sort-Object { "$($_.runId)|$($_.shard)" } -Unique)
        $w = @($ms | ForEach-Object { $_.timing.wallMinutes })
        [void]$o.AppendLine("| $($l.name) | $($ms.Count) | $(@($ms | ForEach-Object { $_.timing.firstStartedAt } | Sort-Object)[0]) | $(($w | Measure-Object -Maximum).Maximum) | $([Math]::Round(($w | Measure-Object -Sum).Sum, 1)) | $([Math]::Round((@($ms | ForEach-Object { $_.timing.pausedMinutes }) | Measure-Object -Sum).Sum, 1)) |")
    }
    [void]$o.AppendLine()
    [void]$o.AppendLine('**Per check** (valid trials that passed it, of valid trials that recorded it)')
    [void]$o.AppendLine()
    [void]$o.AppendLine("| Check | Category | $($names -join ' | ') |")
    [void]$o.AppendLine("|---|---|$(($names | ForEach-Object { '---|' }) -join '')")
    $ids = @($all | Where-Object valid | ForEach-Object { $_.checks } | ForEach-Object id | Sort-Object -Unique)
    foreach ($id in $ids) {
        $cat = @($all | ForEach-Object { $_.checks } | Where-Object id -eq $id | Select-Object -First 1).category
        $cells = foreach ($n in $names) {
            $cs = @($all | Where-Object { $_.lane -eq $n -and $_.valid } | ForEach-Object { @($_.checks | Where-Object id -eq $id) })
            "$(@($cs | Where-Object passed).Count) of $($cs.Count)"
        }
        [void]$o.AppendLine("| $id | $cat | $($cells -join ' | ') |")
    }
    [void]$o.AppendLine()
    [void]$o.AppendLine('**Every failed requirement and harness error, with the judge''s or harness''s reason**')
    [void]$o.AppendLine()
    $any = $false
    foreach ($t in $all | Sort-Object lane, setup, trial) {
        foreach ($fr in $t.failedReqs) { $any = $true; [void]$o.AppendLine("- $($t.lane), $($t.setup) #$($t.trial), requirement $($fr.id): $(("$($fr.reason)" -replace '\s+', ' ').Trim())") }
        if ($t.outcome -ne 'valid') { $any = $true; [void]$o.AppendLine("- $($t.lane), $($t.setup) #$($t.trial): outcome $($t.outcome)$($t.error ? ": $(("$($t.error)" -replace '\s+', ' ').Trim())" : '')") }
    }
    if (-not $any) { [void]$o.AppendLine('- None.') }
    $o.ToString()
} finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
