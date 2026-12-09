#Requires -Version 7.4
<#
.SYNOPSIS
    Combines replay.jsonl files from several machines (replay-ui-checks.ps1) into one table: per app, how often the Tab
    check (Q1) and the keyboard check passed on each machine and core limit. Prints markdown.
.EXAMPLE
    pwsh benchmarks\actions\summarize-replay.ps1 -Path hosted\replay.jsonl, box\replay.jsonl
#>
param([Parameter(Mandatory)][string[]]$Path)
$rows = @(foreach ($p in $Path) { Get-Content $p | Where-Object { $_ -like '{*' } | ForEach-Object { $_ | ConvertFrom-Json } })
$rows = @($rows | Where-Object { -not $_.error })
$machines = @($rows | ForEach-Object { ($_.app -split '/')[0] } | Select-Object -Unique)
$apps = @($rows | ForEach-Object { ($_.app -split '/')[1] } | Sort-Object -Unique)
$head = foreach ($m in $machines) { $cores = @($rows | Where-Object { ($_.app -split '/')[0] -eq $m })[0].machineCores; "$m ($cores logical processors$(if ($m -match '(\d+)cores$') { ", app limited to $($Matches[1])" }))" }
"| App | Check | $($head -join ' | ') |"
"|---|---|$(($machines | ForEach-Object { '---|' }) -join '')"
foreach ($a in $apps) {
    foreach ($check in 'Q1', 'keyboard') {
        $cells = foreach ($m in $machines) {
            $g = @($rows | Where-Object { $_.app -eq "$m/$a" -and $_.$check })
            "$(@($g | Where-Object { $_.$check.status -eq 'pass' }).Count) of $($g.Count)"
        }
        "| $a | $(if ($check -eq 'Q1') { 'Tab moves focus (Q1)' } else { 'Keyboard arithmetic' }) | $($cells -join ' | ') |"
    }
}
