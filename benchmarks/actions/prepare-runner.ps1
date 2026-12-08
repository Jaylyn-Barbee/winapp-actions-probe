#Requires -Version 7.4
<#
.SYNOPSIS
    Prepares a fresh GitHub-hosted Windows runner to run benchmark trials with run.ps1. It stands in for
    setup-runner.ps1, which sets up a Dev Box (Azure sign-in, automatic sign-in, scheduled tasks) and has nothing
    to do on a runner that exists for one job.
.DESCRIPTION
    - Refuses a runner whose image differs from -ExpectedImageVersion, before anything is installed or any credit is spent.
    - Installs the benchmark's own .NET with exactly the SDKs runner-profile.json pins (the image has many others).
    - Puts the pinned Windows SDK Build Tools in the NuGet cache.
    - Turns on Developer Mode, which `winapp run` needs to register an app from a folder.
    - Makes the Copilot token visible to trials (see the note on WINAPP_BENCH_COPILOT_TOKEN below).
    - Writes C:\winapp-bench\box.json with a lane id that names the runner image, so every trial file records which
      image ran it (machine.box) and the pilot summary can refuse a run that mixes images.
    The Copilot CLI itself is installed by run.ps1 (npm ci in benchmarks\apps, pinned to the version runner-profile.json names).
.EXAMPLE
    pwsh benchmarks\actions\prepare-runner.ps1 -ExpectedImageVersion 20261129.326.1
#>
param(
    # The image version the run's plan job recorded. Empty: record this runner's image and don't compare.
    [string]$ExpectedImageVersion,
    [string]$StateDir = 'C:\winapp-bench'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$runnerProfile = Get-Content -Raw (Join-Path $repo 'benchmarks\runner-profile.json') | ConvertFrom-Json

if (-not $env:GITHUB_ACTIONS) { throw 'prepare-runner.ps1 changes machine settings and is only for throwaway GitHub-hosted runners. On a Dev Box, use setup-runner.ps1.' }

# --- The runner image ------------------------------------------------------------------------------------------
$image = [ordered]@{ os = $env:ImageOS; version = $env:ImageVersion; build = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | ForEach-Object { "$($_.CurrentBuild).$($_.UBR)" }) }
if (-not $image.os -or -not $image.version) { throw 'This runner reports no ImageOS or ImageVersion, so the trial could not record which image ran it.' }
Write-Host "Runner image: $($image.os) $($image.version), Windows build $($image.build)"
if ($ExpectedImageVersion -and $image.version -ne $ExpectedImageVersion) {
    # GitHub rolls a new image out over several days, so jobs of one run can land on different images. One run must
    # use one image; this job stops before spending credits. Rerun the whole run once the rollout has finished.
    throw "This runner has image $($image.version), but this run started on $ExpectedImageVersion. One run never mixes runner images; start a new run."
}
if ($env:GITHUB_OUTPUT) { "image_version=$($image.version)" | Add-Content $env:GITHUB_OUTPUT }

New-Item -ItemType Directory -Force $StateDir | Out-Null

# --- The benchmark's own .NET ----------------------------------------------------------------------------------
$dotnetRoot = Join-Path $StateDir 'dotnet'
$installer = Join-Path $env:RUNNER_TEMP 'dotnet-install.ps1'
Invoke-WebRequest 'https://dot.net/v1/dotnet-install.ps1' -OutFile $installer
foreach ($sdk in @($runnerProfile.pins.dotnetSdks)) {
    & $installer -Version $sdk -InstallDir $dotnetRoot -NoPath
    if ($LASTEXITCODE) { throw ".NET SDK $sdk did not install (exit $LASTEXITCODE)." }
}

# --- Windows SDK Build Tools in the NuGet cache (what winapp and the tasks harness use) --------------------------
$buildTools = $runnerProfile.pins.windowsSdkBuildTools
if ($buildTools) {
    $fetch = Join-Path $env:RUNNER_TEMP 'buildtools-fetch'
    New-Item -ItemType Directory -Force $fetch | Out-Null
    "<Project Sdk=`"Microsoft.NET.Sdk`"><PropertyGroup><TargetFramework>net10.0</TargetFramework></PropertyGroup><ItemGroup><PackageDownload Include=`"Microsoft.Windows.SDK.BuildTools`" Version=`"[$buildTools]`" /></ItemGroup></Project>" |
        Set-Content (Join-Path $fetch 'fetch.csproj') -Encoding utf8NoBOM
    & (Join-Path $dotnetRoot 'dotnet.exe') restore (Join-Path $fetch 'fetch.csproj') --nologo -v q
    if ($LASTEXITCODE) { throw "Microsoft.Windows.SDK.BuildTools $buildTools did not download (exit $LASTEXITCODE)." }
}

# --- Developer Mode, as the repo's own UI test job sets it --------------------------------------------------------
reg add 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' /t REG_DWORD /v AllowDevelopmentWithoutDevLicense /d 1 /f | Out-Null

# --- Keys every Windows 11 user has ---------------------------------------------------------------------------------
# Some hosted runners of one image lack the user's Run key (seen in the probe). An app that registers itself to start
# at sign-in by opening that key would then fail the sign-in check (G7) for a reason a real PC never has.
if (-not (Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run')) { New-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Force | Out-Null }

# --- The Copilot token ---------------------------------------------------------------------------------------------
# run.ps1 starts trials from the environment a fresh sign-in gets (the registry's user and machine variables), so a
# token in this job's environment never reaches them. On a Dev Box the token comes from Copilot CLI's own sign-in.
# Here it comes from the workflow secret, saved as this throwaway runner's user variable. The agent can read it, as it
# can on a Dev Box, so the secret must be a fine-grained token with only the Copilot Requests permission.
if ($env:WINAPP_BENCH_COPILOT_TOKEN) {
    [Environment]::SetEnvironmentVariable('COPILOT_GITHUB_TOKEN', $env:WINAPP_BENCH_COPILOT_TOKEN, 'User')
} else { Write-Warning 'No WINAPP_BENCH_COPILOT_TOKEN: trials will have no Copilot sign-in. Fine for -PlanOnly and checker validation only.' }

# --- The lane id every trial records -------------------------------------------------------------------------------
$lane = "actions-$($image.os)-$($image.version)"
[ordered]@{ box = $lane; setupHash = $null; hostedImage = $image; preparedAt = (Get-Date).ToUniversalTime().ToString('o') } |
    ConvertTo-Json | Set-Content (Join-Path $StateDir 'box.json') -Encoding utf8NoBOM
Write-Host "Prepared lane $lane."
