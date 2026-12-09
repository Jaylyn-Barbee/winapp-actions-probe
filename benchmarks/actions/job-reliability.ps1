#Requires -Version 7.4
<#
.SYNOPSIS
    Reliability numbers for benchmark workflow runs on GitHub Actions, from the GitHub API: per run, how many jobs
    succeeded, which step each failed job stopped at, how long jobs queued, how many ran at once, and the wall time.
.EXAMPLE
    pwsh benchmarks\actions\job-reliability.ps1 -Repo Jaylyn-Barbee/winapp-actions-probe -Run 48319728552, 48323432339 -Json reliability.json
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$Repo,
    [Parameter(Mandatory)][long[]]$Run,
    [string]$Json
)
$ErrorActionPreference = 'Stop'
if ($Json -and [IO.Path]::GetExtension($Json) -ne '.json') { throw "-Json must name a .json file, not '$Json'." }

function Get-Median([double[]]$Values) {
    if (-not $Values.Count) { return $null }
    $s = @($Values | Sort-Object); $m = [int][Math]::Floor($s.Count / 2)
    return ($s.Count % 2) ? $s[$m] : ($s[$m - 1] + $s[$m]) / 2
}

$rows = foreach ($id in $Run) {
    $info = gh api "repos/$Repo/actions/runs/$id" | ConvertFrom-Json
    $jobs = @((gh api "repos/$Repo/actions/runs/$id/jobs?per_page=100&filter=latest" --paginate | ConvertFrom-Json).jobs)
    # Only jobs that ran on a runner: a skipped job, or one still waiting for approval, has no start or end.
    $ran = @($jobs | Where-Object { $_.started_at -and $_.completed_at -and $_.conclusion -ne 'skipped' })
    $timed = foreach ($j in $ran) {
        [pscustomobject]@{
            name = $j.name; conclusion = $j.conclusion
            queueMin = ([datetime]$j.started_at - [datetime]$j.created_at).TotalMinutes
            runMin = ([datetime]$j.completed_at - [datetime]$j.started_at).TotalMinutes
            start = [datetime]$j.started_at; end = [datetime]$j.completed_at
            failedStep = (@($j.steps | Where-Object conclusion -eq 'failure') | Select-Object -First 1)?.name
        }
    }
    $timed = @($timed)
    $peak = ($timed | ForEach-Object { $t = $_.start; @($timed | Where-Object { $_.start -le $t -and $_.end -gt $t }).Count } | Measure-Object -Maximum).Maximum
    $failed = @($timed | Where-Object conclusion -notin 'success', 'skipped')
    [ordered]@{
        run = $id; workflow = $info.name; url = $info.html_url; created = $info.created_at
        jobs = $timed.Count; succeeded = @($timed | Where-Object conclusion -eq 'success').Count
        failed = @($failed | ForEach-Object { [ordered]@{ job = $_.name; conclusion = $_.conclusion; step = $_.failedStep } })
        queueMedianMin = [Math]::Round((Get-Median @($timed.queueMin)), 1)
        queueMaxMin = [Math]::Round(($timed.queueMin | Measure-Object -Maximum).Maximum, 1)
        jobMedianMin = [Math]::Round((Get-Median @($timed.runMin)), 1)
        peakConcurrent = $peak
        wallMin = $timed ? [Math]::Round((($timed.end | Measure-Object -Maximum).Maximum - ($timed.start | Measure-Object -Minimum).Minimum).TotalMinutes, 1) : $null
        runnerMinutes = [Math]::Round(($timed.runMin | Measure-Object -Sum).Sum)
    }
}
$rows = @($rows)
foreach ($r in $rows) {
    "{0} ({1}): {2} of {3} jobs succeeded; queue median {4} min, max {5}; job median {6} min; at most {7} at once; wall {8} min; {9} runner-minutes" -f $r.run, $r.workflow, $r.succeeded, $r.jobs, $r.queueMedianMin, $r.queueMaxMin, $r.jobMedianMin, $r.peakConcurrent, $r.wallMin, $r.runnerMinutes | Write-Host
    foreach ($f in $r.failed) { "  {0}: {1} at '{2}'" -f $f.job, $f.conclusion, $f.step | Write-Host }
}
if ($Json) { $rows | ConvertTo-Json -Depth 5 | Set-Content $Json -Encoding utf8NoBOM }
