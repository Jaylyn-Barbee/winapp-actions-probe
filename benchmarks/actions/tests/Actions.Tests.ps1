#Requires -Version 7.4
# Tests for the GitHub Actions pilot scripts: one job per trial, the credit cap, and refusing mixed runner images.

BeforeAll {
    $script:dir = Join-Path $PSScriptRoot '..'
    $script:pwsh = (Get-Process -Id $PID).Path
    function Invoke-Script([string]$Name, [string[]]$Arguments) {
        $out = & $script:pwsh -NoProfile -File (Join-Path $script:dir $Name) @Arguments 2>&1 | Out-String
        [pscustomobject]@{ Exit = $LASTEXITCODE; Text = $out }
    }
    function New-Trial([string]$Path, [string]$Setup, [int]$Trial, [string]$Box, [string]$Hash = 'h1', [string]$Outcome = 'valid', [bool]$Passed = $true, [string]$Copilot = '1.0.96') {
        $t = [ordered]@{ schemaVersion = 2; planRow = $Trial; scenario = 'calc'; model = 'claude-sonnet-5.5'; setup = $Setup; trial = $Trial; outcome = $Outcome; passed = $Passed
            usage = @{ nanoAiu = 90000000000; wallClockMs = 360000 }; fingerprint = @{ hash = $Hash; copilotCli = $Copilot; dotnetSdk = '10.0.404'; windowsSdkBuildTools = '10.0.28000.2957'; plugins = @{ winapp = 'c0ffee' } }; judge = @{ model = 'gpt-6.1-sol' }; machine = @{ box = $Box } }
        New-Item -ItemType Directory -Force (Split-Path $Path) | Out-Null
        $t | ConvertTo-Json -Depth 5 | Set-Content $Path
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
    It 'refuses a pilot whose versions differ from a box run''s pins' {
        New-Trial "TestDrive:\pins\a\t1.json" 'barebones' 1 'actions-win25-20261129.326.1' -Copilot '1.0.118'
        $r = Invoke-Script 'summarize-pilot.ps1' @('-From', (Join-Path $TestDrive 'pins'), '-PluginsCommit', 'c0ffee')
        $r.Exit | Should -Be 1
        $r.Text | Should -Match 'copilotCli is 1\.0\.118, not 1\.0\.96'
    }
}

Describe 'export-trial.ps1' {
    It 'removes the token from text files and the shard zip, and deletes binary files that hold it' {
        $home_ = Join-Path $TestDrive 'bench'; $secret = 'github_pat_TEST' + ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force "$home_\out", "$home_\runs\r\attempts\row-1-1\app\bin", "$TestDrive\zipsrc" | Out-Null
        Set-Content "$home_\runs\r\attempts\row-1-1\runner.log" "env COPILOT_GITHUB_TOKEN=$secret done"
        [IO.File]::WriteAllBytes("$home_\runs\r\attempts\row-1-1\dump.bin", [byte[]](0, 1) + [Text.Encoding]::Unicode.GetBytes($secret))
        Set-Content "$home_\runs\r\attempts\row-1-1\app\bin\App.dll" 'build output'
        Set-Content "$TestDrive\zipsrc\trial.json" "{ ""error"": ""$secret"" }"
        Compress-Archive "$TestDrive\zipsrc\*" "$home_\out\shard.zip"
        $env:WINAPP_BENCH_SECRET = $secret
        try { $r = Invoke-Script 'export-trial.ps1' @('-Out', (Join-Path $TestDrive 'export'), '-BenchHome', $home_) } finally { $env:WINAPP_BENCH_SECRET = $null }
        $r.Exit | Should -Be 0
        $out = Join-Path $TestDrive 'export'
        Get-Content "$out\runs\r\attempts\row-1-1\runner.log" -Raw | Should -Match '<redacted>'
        Get-Content "$out\runs\r\attempts\row-1-1\runner.log" -Raw | Should -Not -Match ([regex]::Escape($secret))
        Test-Path "$out\runs\r\attempts\row-1-1\dump.bin" | Should -BeFalse
        Test-Path "$out\runs\r\attempts\row-1-1\app\bin" | Should -BeFalse
        Expand-Archive "$out\shard.zip" "$TestDrive\check" -Force
        Get-Content "$TestDrive\check\trial.json" -Raw | Should -Not -Match ([regex]::Escape($secret))
    }

    It 'cleans zips inside the run folder and the base64 form of the token' {
        $home_ = Join-Path $TestDrive 'bench2'; $secret = 'github_pat_TEST' + ([guid]::NewGuid().ToString('n'))
        $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($secret))
        New-Item -ItemType Directory -Force "$home_\runs\r", "$TestDrive\inner" | Out-Null
        Set-Content "$home_\runs\r\auth.log" "Authorization: Basic $b64"
        Set-Content "$TestDrive\inner\env.txt" "COPILOT_GITHUB_TOKEN=$secret"
        Compress-Archive "$TestDrive\inner\*" "$home_\runs\r\agent-made.zip"
        $env:WINAPP_BENCH_SECRET = $secret
        try { $r = Invoke-Script 'export-trial.ps1' @('-Out', (Join-Path $TestDrive 'export2'), '-BenchHome', $home_) } finally { $env:WINAPP_BENCH_SECRET = $null }
        $r.Exit | Should -Be 0
        Get-Content "$TestDrive\export2\runs\r\auth.log" -Raw | Should -Not -Match ([regex]::Escape($b64))
        Expand-Archive "$TestDrive\export2\runs\r\agent-made.zip" "$TestDrive\check2" -Force
        Get-Content "$TestDrive\check2\env.txt" -Raw | Should -Not -Match ([regex]::Escape($secret))
    }

    It 'leaves nothing to upload when it fails' {
        $home_ = Join-Path $TestDrive 'bench3'; New-Item -ItemType Directory -Force "$home_\runs\r" | Out-Null
        $secret = 'github_pat_TEST' + ([guid]::NewGuid().ToString('n'))
        Set-Content "$home_\runs\r\runner.log" "token $secret"
        # Named like a zip but isn't one, so the export fails partway through.
        Set-Content "$home_\runs\r\broken.zip" 'not a zip'
        $env:WINAPP_BENCH_SECRET = $secret
        try { $r = Invoke-Script 'export-trial.ps1' @('-Out', (Join-Path $TestDrive 'export3'), '-BenchHome', $home_) } finally { $env:WINAPP_BENCH_SECRET = $null }
        $r.Exit | Should -Not -Be 0
        Test-Path (Join-Path $TestDrive 'export3') | Should -BeFalse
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

Describe 'tasks\run.ps1 -Isolation Runner' {
    BeforeAll {
        $script:tasksRun = Join-Path $PSScriptRoot '..\..\tasks\run.ps1'
        function Invoke-Tasks([hashtable]$Env, [string[]]$Arguments) {
            $saved = @{}; foreach ($k in 'GITHUB_ACTIONS', 'ImageOS') { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $Env[$k]) }
            try { & $script:pwsh -NoProfile -File $script:tasksRun @Arguments 2>&1 | Out-String }
            finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
        }
    }

    It 'refuses to run directly on a machine that is not a hosted runner' {
        Invoke-Tasks @{} @('-Validate', '-Isolation', 'Runner', '-Task', 'winui-toolbar-names', '-ValidateMode', 'noop', '-OutDir', (Join-Path $TestDrive 'a')) |
            Should -Match 'throwaway GitHub-hosted'
    }

    It 'refuses more than one run on one runner' {
        Invoke-Tasks @{ ImageOS = 'win25' } @('-Validate', '-Isolation', 'Runner', '-Task', 'winui-toolbar-names', '-ValidateMode', 'solve,noop', '-OutDir', (Join-Path $TestDrive 'b')) |
            Should -Match 'exactly one run per runner'
    }
}
