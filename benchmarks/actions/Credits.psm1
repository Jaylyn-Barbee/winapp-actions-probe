#Requires -Version 7.4
# Shared by estimate-cost.ps1 and plan-matrix.ps1: what one trial is expected to cost, from credits-per-trial.json.

function Get-CreditTable {
    param([string]$Path = (Join-Path $PSScriptRoot 'credits-per-trial.json'))
    Get-Content -Raw $Path | ConvertFrom-Json -AsHashtable
}

function Get-TrialCredits {
    # The agent's expected credits for one trial: a measured mean for this scenario, model and setup when the table has
    # one, else the track and model average. -WithJudge adds the judge allowance.
    param([Parameter(Mandatory)][hashtable]$Table, [Parameter(Mandatory)][string]$Track, [string]$Scenario, [Parameter(Mandatory)][string]$Model, [string]$Setup, [switch]$WithJudge)
    $measured = $Table['byScenario']?[$Track]?[$Scenario]?[$Model]?[$Setup]
    $agent = [double]($null -ne $measured ? $measured : $Table['average'][$Track][$Model])
    if ($WithJudge) { $agent += [double]($Table['judgePerTrial']?[$Track] ?? 0) }
    $agent
}

Export-ModuleMember -Function Get-CreditTable, Get-TrialCredits
