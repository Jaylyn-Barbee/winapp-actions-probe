#Requires -Version 7.4
# Tests for the GitHub Actions pilot scripts: one job per trial, the credit cap, and refusing mixed runner images.

BeforeAll {
    $script:dir = Join-Path $PSScriptRoot '..'
    $script:pwsh = (Get-Process -Id $PID).Path
    function Invoke-Script([string]$Name, [string[]]$Arguments) {
        $out = & $script:pwsh -NoProfile -File (Join-Path $script:dir $Name) @Arguments 2>&1 | Out-String
        [pscustomobject]@{ Exit = $LASTEXITCODE; Text = $out }
    }
    function New-Trial([string]$Path, [string]$Setup, [int]$Trial, [string]$Box, [string]$Hash = 'h1', [string]$Outcome = 'valid', [bool]$Passed = $true) {
        $t = [ordered]@{ schemaVersion = 2; planRow = $Trial; scenario = 'calc'; model = 'claude-sonnet-5.5'; setup = $Setup; trial = $Trial; outcome = $Outcome; passed = $Passed
            usage = @{ nanoAiu = 90000000000; wallClockMs = 360000 }; fingerprint = @{ hash = $Hash }; machine = @{ box = $Box } }
        New-Item -ItemType Directory -Force (Split-Path $Path) | Out-Null
        $t | ConvertTo-Json -Depth 4 | Set-Content $Path
    }
}

Describe 'plan-matrix.ps1' {
    It 'gives every trial its own matrix entry' {
        $r = Invoke-Script 'plan-matrix.ps1' @('-Track', 'app-builds', '-Scenario', 'calc', '-Model', 'claude-sonnet-5.5', '-Setup', 'barebones,cli-only', '-Trials', '2', '-MaxCredits', '1000', '-RunKey', '7')
        $r.Exit | Should -Be 0
        $m = ($r.Text -split "`r?`n" | Where-Object { $_ -like '{"include"*' }) | ConvertFrom-Json
        @($m.include).Count | Should -Be 4
        @($m.include | ForEach-Object { "$($_.setup)#$($_.trial)" } | Sort-Object -Unique).Count | Should -Be 4
        $m.include[0].label | Should -Match '^[a-z0-9][a-z0-9-]*$'
    }

    It 'refuses a run whose estimate is over the approved cap' {
        $r = Invoke-Script 'plan-matrix.ps1' @('-Track', 'app-builds', '-Scenario', 'calc', '-Model', 'claude-opus-5.5', '-MaxCredits', '100', '-RunKey', '7')
        $r.Exit | Should -Not -Be 0
        $r.Text | Should -Match 'over the approved cap'
    }

    It 'never runs skills on a held-out app' {
        $r = Invoke-Script 'plan-matrix.ps1' @('-Track', 'app-builds', '-Scenario', 'text-editor', '-Model', 'claude-haiku-5.5', '-Trials', '1', '-MaxCredits', '1000', '-RunKey', '7')
        $m = ($r.Text -split "`r?`n" | Where-Object { $_ -like '{"include"*' }) | ConvertFrom-Json
        @($m.include | Where-Object setup -eq 'cli-plus-skills').Count | Should -Be 0
    }
}

Describe 'summarize-pilot.ps1' {
    It 'tables a pilot that ran on one image' {
        New-Trial "TestDrive:\one\a\t1.json" 'barebones' 1 'actions-win25-20261129.326.1'
        New-Trial "TestDrive:\one\b\t2.json" 'barebones' 2 'actions-win25-20261129.326.1' -Passed $false
        $r = Invoke-Script 'summarize-pilot.ps1' @('-From', (Join-Path $TestDrive 'one'))
        $r.Exit | Should -Be 0
        $r.Text | Should -Match '1 of 2 valid trials passed'
    }

    It 'refuses a pilot whose trials ran on two runner images' {
        New-Trial "TestDrive:\two\a\t1.json" 'barebones' 1 'actions-win25-20261129.326.1'
        New-Trial "TestDrive:\two\b\t2.json" 'barebones' 2 'actions-win25-20261206.400.1'
        $r = Invoke-Script 'summarize-pilot.ps1' @('-From', (Join-Path $TestDrive 'two'))
        $r.Exit | Should -Be 1
        $r.Text | Should -Match '2 runner images'
    }
}

Describe 'prepare-runner.ps1' {
    It 'stops before installing anything when the runner image differs from the run''s' {
        $saved = @{}; foreach ($n in 'GITHUB_ACTIONS', 'ImageOS', 'ImageVersion', 'GITHUB_OUTPUT') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
        try {
            $env:GITHUB_ACTIONS = 'true'; $env:ImageOS = 'win25-vs2026'; $env:ImageVersion = '20261206.400.1'; $env:GITHUB_OUTPUT = $null
            $r = Invoke-Script 'prepare-runner.ps1' @('-ExpectedImageVersion', '20261129.326.1', '-StateDir', (Join-Path $TestDrive 'state'))
        } finally { foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) } }
        $r.Exit | Should -Not -Be 0
        $r.Text | Should -Match 'never mixes runner images'
        Test-Path (Join-Path $TestDrive 'state') | Should -BeFalse
    }
}
