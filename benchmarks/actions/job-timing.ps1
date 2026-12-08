#Requires -Version 7.4
<#
.SYNOPSIS
    How long each trial job of a pilot run took, split into waiting, checkout, runner preparation, the agent session (a trial's
    usage.wallClockMs) and the rest of run.ps1: from the GitHub API's job
    and step times and each trial file's wallClockMs. Prints markdown. Needs gh signed in with read access to the repo.
.EXAMPLE
    pwsh benchmarks\actions\job-timing.ps1 -Repo Jaylyn-Barbee/winapp-actions-probe -RunId 48162244762 -Results results
#>
param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$RunId, [Parameter(Mandatory)][string]$Results)
$ErrorActionPreference = 'Stop'
$jobs = (gh api "repos/$Repo/actions/runs/$RunId/jobs?per_page=100" | ConvertFrom-Json).jobs | Where-Object { $_.steps.name -contains 'Run one trial' }
$trialMinutes = @{}
foreach ($f in Get-ChildItem $Results -Recurse -File -Filter *.json | Where-Object { $_.FullName -match '[\\/]trials[\\/]' -and $_.FullName -notmatch '[\\/]package[\\/]' }) {
    $t = Get-Content -Raw $f.FullName | ConvertFrom-Json
    $trialMinutes["$($t.scenario) $($t.model) $($t.setup) #$($t.trial)"] = $t.usage.wallClockMs / 60000
}
$m = { param($a, $b) ([datetime]$b - [datetime]$a).TotalMinutes }
$rows = foreach ($j in $jobs) {
    $step = { param($n) $j.steps | Where-Object name -eq $n }
    $run = & $step 'Run one trial'
    $trial = $trialMinutes[$j.name]
    [pscustomobject]@{
        Job = $j.name
        Queue = & $m $j.created_at $j.started_at
        Checkout = & $m (& $step 'Checkout (with tags, for the release under test)').started_at (& $step 'Checkout (with tags, for the release under test)').completed_at
        Prepare = & $m (& $step 'Prepare this runner').started_at (& $step 'Prepare this runner').completed_at
        RunPs1 = & $m $run.started_at $run.completed_at
        Trial = $trial
        Job_ = & $m $j.started_at $j.completed_at
    }
}
$r1 = { param($v) if ($null -eq $v) { '–' } else { [Math]::Round($v, 1) } }
"| Job | Waiting (approval and queue) | Checkout | Prepare runner | Agent session | Rest of run.ps1 (setup, preflight, build and launch checks, judge, packaging) | Whole job |"
"|---|---|---|---|---|---|---|"
foreach ($r in $rows | Sort-Object Job) { "| $($r.Job) | $(& $r1 $r.Queue) | $(& $r1 $r.Checkout) | $(& $r1 $r.Prepare) | $(& $r1 $r.Trial) | $(& $r1 ($r.Trial ? $r.RunPs1 - $r.Trial : $null)) | $(& $r1 $r.Job_) |" }
$prep = @($rows | ForEach-Object { $_.Checkout + $_.Prepare })
""
"Checkout and runner preparation per job, in minutes: mean $([Math]::Round(($prep | Measure-Object -Average).Average, 1)), max $([Math]::Round(($prep | Measure-Object -Maximum).Maximum, 1)). Whole job, in minutes: mean $([Math]::Round(($rows.Job_ | Measure-Object -Average).Average, 1)), max $([Math]::Round(($rows.Job_ | Measure-Object -Maximum).Maximum, 1)). Wall time from the first job start to the last job end: $([Math]::Round((([datetime[]]$jobs.completed_at | Measure-Object -Maximum).Maximum - ([datetime[]]$jobs.started_at | Measure-Object -Minimum).Minimum).TotalMinutes, 1)) minutes."
