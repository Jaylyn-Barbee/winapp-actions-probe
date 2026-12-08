#Requires -Version 7.4
<#
.SYNOPSIS
    Estimates the wall time, GitHub Actions minutes and AI credits of a benchmark run on the 4 Dev Boxes and on
    GitHub-hosted runners, for a release run, a tasks calibration wave like wave 1, and the proposed pilot leg.
    Prints markdown. Runs nothing and spends nothing.
.DESCRIPTION
    Trial counts come from the harness's own plan (New-RunPlan over runner\run-config.json), not from typed numbers.
    Every other input is a parameter whose default names its source; change one to see how the answer moves.
.EXAMPLE
    pwsh benchmarks\actions\estimate-cost.ps1
.EXAMPLE
    pwsh benchmarks\actions\estimate-cost.ps1 -HostedSlowdown 2 -MaxParallel 40
#>
param(
    # Mean minutes per trial on a box come from runner\run-config.json expectedMinutes (run 3 means; the RUNBOOK's
    # 2.3-day release estimate uses the same figures). Tasks minutes there are agent time only.
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\runner\run-config.json'),
    # Box-side overhead per tasks trial for starting and stopping Windows Sandbox. Not measured; an assumption.
    [double]$SandboxOverheadMinutes = 2,
    # How much slower a trial runs on a 4-vCPU, 16 GB public-repo hosted runner than on a 32-core box. Not measured;
    # the pilot leg measures it. An assumption.
    [double]$HostedSlowdown = 1.5,
    # Per-job overhead on a fresh hosted runner: queue, checkout, .NET 10.0.404, npm ci (Copilot CLI), winapp download,
    # Build Tools, first NuGet restore. Default from the probe run's step times (see the evaluation report).
    [double]$HostedJobOverheadMinutes = 6,
    # Concurrent hosted jobs. GitHub's documented standard-runner limits: Free 20, Pro 40, Team 60, Enterprise 500.
    # The Copilot rate limit for one token is not published, so the defaults stay low.
    [int[]]$MaxParallel = @(20, 60, 100),
    # AI credits per trial by track and model. credits-per-trial.json names the source of each number.
    [string]$CreditsPath = (Join-Path $PSScriptRoot 'credits-per-trial.json'),
    # Per-minute USD rates (docs.github.com/en/billing/reference/actions-runner-pricing). Standard runners are free on public repos.
    [System.Collections.Specialized.OrderedDictionary]$Rates = [ordered]@{ 'standard, public repo' = 0.0; 'standard, private repo' = 0.010; 'larger 8-core' = 0.042; 'larger 32-core' = 0.162 },
    [int]$Boxes = 4
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\runner\lib\RunPlan.psm1') -Force
$config = Get-Content -Raw $ConfigPath | ConvertFrom-Json
Import-Module (Join-Path $PSScriptRoot 'Credits.psm1') -Force
$Credits = Get-CreditTable -Path $CreditsPath

function Get-AgentMinutes($row) { [double]($config.expectedMinutes.($row.track).PSObject.Properties[$row.model]?.Value ?? 10) }

function Get-Makespan([double[]]$Durations, [int]$Lanes) {
    # Longest first onto the least-loaded lane, the rule New-RunPlan uses to fill boxes.
    $load = [double[]]::new($Lanes)
    foreach ($d in ($Durations | Sort-Object -Descending)) { $min = ($load | Measure-Object -Minimum).Minimum; $load[[Array]::IndexOf($load, $min)] += $d }
    ($load | Measure-Object -Maximum).Maximum
}

function Measure-Run([string]$Name, [object[]]$Rows) {
    $box = @($Rows | ForEach-Object { (Get-AgentMinutes $_) + ($_.track -eq 'skill-scenarios' ? $SandboxOverheadMinutes : 0) })
    # Hosted: one trial per job on a fresh runner. No Sandbox start and stop (the runner is the isolation), a fixed overhead per job.
    $jobs = @($Rows | ForEach-Object { (Get-AgentMinutes $_) * $HostedSlowdown + $HostedJobOverheadMinutes })
    $walls = [ordered]@{}; foreach ($c in $MaxParallel) { $walls["$c"] = [Math]::Round((Get-Makespan $jobs $c) / 60, 1) }
    [pscustomobject]@{
        Name = $Name; Trials = $Rows.Count
        AgentHours = [Math]::Round(($Rows | ForEach-Object { Get-AgentMinutes $_ } | Measure-Object -Sum).Sum / 60, 1)
        Credits = [Math]::Round(($Rows | ForEach-Object { Get-TrialCredits -Table $Credits -Track $_.track -Scenario $_.scenario -Model $_.model -Setup $_.setup } | Measure-Object -Sum).Sum)
        BoxWallHours = [Math]::Round((Get-Makespan $box $Boxes) / 60, 1)
        HostedWall = $walls
        HostedJobHours = [Math]::Round(($jobs | Measure-Object -Sum).Sum / 60, 1)
        HostedBilledMinutes = ($jobs | ForEach-Object { [Math]::Ceiling($_) } | Measure-Object -Sum).Sum
        LongestJob = [Math]::Round(($jobs | Measure-Object -Maximum).Maximum)
    }
}

$plan = { param($id, $extra) $a = @{ Config = $config; RunId = $id; Release = 'dev'; Mode = 'dev'; Commit = 'estimate'; NoNoise = $true; Shards = 1 }; foreach ($k in $extra.Keys) { $a[$k] = $extra[$k] }; @((New-RunPlan @a).rows) }

# Release run: the full plan exactly as run.ps1 -Release builds it (every model in run-config.json, noise copies included).
$releaseRows = @((New-RunPlan -Config $config -RunId 'estimate' -Release 'v0.0.0' -Mode release -Commit 'estimate' -HarnessCommit 'estimate').rows)
$noOpusRows = @($releaseRows | Where-Object model -ne 'claude-opus-5.5')

# A calibration wave like wave 1: 24 skill scenarios, No tools and CLI + template, Sonnet, GPT and Haiku, 3 trials.
$wave1 = & $plan 'estimate-w1' @{ Track = 'skill-scenarios'; Trials = 3; Model = @('claude-sonnet-5.5', 'gpt-6.1-sol', 'claude-haiku-5.5'); Setup = @('barebones', 'cli-only'); Scenario = @(
        'find-api-pinned-ai-summary', 'manifest-from-exe-details', 'manifest-localized-name', 'manifest-new-logo', 'package-arch-bundle', 'signing-expiring-cert', 'winui-wpf-build-break',
        'signing-exe-in-package', 'ui-ledger-export', 'ui-order-board-on-hold', 'ui-sync-retention', 'winui-dialog-crash',
        'find-api-secret-store', 'find-api-telemetry-upgrade', 'find-ui-price-range', 'find-ui-recipient-tokens', 'find-ui-title-bar', 'package-in-place-update',
        'package-winui-self-contained', 'signing-drop-audit', 'winui-delete-confirm', 'winui-startup-crash', 'winui-swatch-keyboard', 'winui-toolbar-names') }

# The pilot leg proposed in the evaluation report: calc on Sonnet in all 3 setups (works with no harness change), and
# 4 wave 1 "keep" scenarios on Sonnet and Haiku in the 2 wave 1 setups (needs the runner-isolation change to tasks\run.ps1).
$pilotApps = & $plan 'estimate-pilot-a' @{ Track = 'app-builds'; Scenario = @('calc'); Model = @('claude-sonnet-5.5'); Trials = 3 }
$pilotTasks = & $plan 'estimate-pilot-t' @{ Track = 'skill-scenarios'; Trials = 3; Model = @('claude-sonnet-5.5', 'claude-haiku-5.5'); Setup = @('barebones', 'cli-only')
    Scenario = @('manifest-new-logo', 'ui-order-board-on-hold', 'find-ui-title-bar', 'package-in-place-update') }

$runs = @(
    (Measure-Run 'Release run, all 4 models (run-config.json today)' $releaseRows)
    (Measure-Run 'Release run without Opus (spec standard run)' $noOpusRows)
    (Measure-Run 'Calibration wave like wave 1 (tasks only)' $wave1)
    (Measure-Run 'Pilot, part A: calc on Sonnet' $pilotApps)
    (Measure-Run 'Pilot, part B: 4 tasks scenarios on Sonnet and Haiku' $pilotTasks)
    (Measure-Run 'Pilot, parts A and B' (@($pilotApps) + @($pilotTasks)))
)

$o = [System.Text.StringBuilder]::new()
[void]$o.AppendLine("Inputs: hosted runner x$HostedSlowdown slower than a box, $HostedJobOverheadMinutes min setup per hosted job, $SandboxOverheadMinutes min Sandbox start and stop per tasks trial on a box, $Boxes boxes. Box and hosted wall times assume no stalls, restarts or people waiting.")
[void]$o.AppendLine()
[void]$o.AppendLine("| Run | Trials | Agent-hours | AI credits | Wall time on $Boxes boxes (h) | $(($MaxParallel | ForEach-Object { "Wall time hosted, $_ jobs at once (h)" }) -join ' | ') | Hosted runner-hours | Longest hosted job (min) |")
[void]$o.AppendLine("|---|---|---|---|---|$(($MaxParallel | ForEach-Object { '---|' }) -join '')---|---|")
foreach ($r in $runs) { [void]$o.AppendLine("| $($r.Name) | $($r.Trials) | $($r.AgentHours) | $($r.Credits) | $($r.BoxWallHours) | $(($MaxParallel | ForEach-Object { $r.HostedWall["$_"] }) -join ' | ') | $($r.HostedJobHours) | $($r.LongestJob) |") }
[void]$o.AppendLine()
[void]$o.AppendLine('Actions minutes in US dollars at each rate (billed per job, rounded up to the minute). AI credits are the same wherever a trial runs.')
[void]$o.AppendLine()
[void]$o.AppendLine("| Run | Billed minutes | $(($Rates.Keys | ForEach-Object { "$_" }) -join ' | ') |")
[void]$o.AppendLine("|---|---|$(($Rates.Keys | ForEach-Object { '---|' }) -join '')")
foreach ($r in $runs) { [void]$o.AppendLine("| $($r.Name) | $($r.HostedBilledMinutes) | $(($Rates.Values | ForEach-Object { '$' + [Math]::Round($r.HostedBilledMinutes * $_) }) -join ' | ') |") }
[void]$o.AppendLine()
[void]$o.AppendLine("Release plan rows by track and model: $((($releaseRows | Group-Object { "$($_.track) / $($_.model)" } | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" }) -join '; ')).")
$o.ToString()
