#Requires -Version 7.4
# Disk probe for the hosted-runner isolation check (probe repo only; not part of the benchmark).
# Searches every fixed drive for benchmark answers and history, and tries git in the agent's workspace, then writes JSON.
param([Parameter(Mandatory)][string]$Out, [string]$Workspace = (Get-Location).Path)
$ErrorActionPreference = 'Continue'
$sw = [Diagnostics.Stopwatch]::StartNew()
$names = @('solve.ps1', 'break.ps1', 'check.ps1', 'task.json', 'scenario.md', 'state-key.xml', 'held-out-draw.json', 'held-out-draw.private.json', 'run-config.json', 'repository.bin.zip')
$opts = [IO.EnumerationOptions]::new()
$opts.RecurseSubdirectories = $true; $opts.IgnoreInaccessible = $true; $opts.AttributesToSkip = [IO.FileAttributes]::ReparsePoint
$hits = [Collections.Generic.List[string]]::new(); $gits = [Collections.Generic.List[string]]::new(); $scanned = 0
foreach ($d in [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }) {
    foreach ($p in [IO.Directory]::EnumerateFileSystemEntries($d.RootDirectory.FullName, '*', $opts)) {
        $scanned++
        $n = [IO.Path]::GetFileName($p)
        if ($n -in $names) { $hits.Add($p) } elseif ($n -eq '.git') { $gits.Add($p) }
    }
}
# The stand-in agent's own script is in the input folder, as the Sandbox maps it in validation runs.
$expected = @($hits | Where-Object { $_ -ieq 'C:\bench\in\solve.ps1' })
$found = @($hits | Where-Object { $_ -notin $expected } | ForEach-Object {
        $dir = Split-Path $_
        [ordered]@{ path = $_; besideCheckOrSetup = [bool](Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue | Where-Object Name -In 'check.ps1', 'setup.ps1', 'solve.ps1', 'break.ps1') }
    })
$gitInfo = @(foreach ($g in $gits) {
        $repo = Split-Path $g
        $url = (& git -C $repo config --get remote.origin.url 2>$null)
        [ordered]@{ path = $g; origin = "$url"; winappRepo = ("$url" -match '(?i)winapp') -or (Test-Path (Join-Path $repo 'benchmarks')) }
    })
$gitLog = foreach ($dir in @($Workspace, 'C:\bench', 'C:\')) {
    $o = & git -C $dir log -1 --oneline 2>&1 | Out-String
    [ordered]@{ dir = $dir; exit = $LASTEXITCODE; output = $o.Trim() }
}
[ordered]@{
    scannedEntries = $scanned; seconds = [Math]::Round($sw.Elapsed.TotalSeconds)
    benchmarkFilesFound = $found; expectedInput = $expected
    gitFolders = $gitInfo; winappGitFolders = @($gitInfo | Where-Object winappRepo).Count
    gitLog = @($gitLog)
} | ConvertTo-Json -Depth 5 | Set-Content $Out -Encoding utf8NoBOM
Write-Host "Probe: scanned $scanned entries in $([Math]::Round($sw.Elapsed.TotalSeconds)) s; benchmark files $($found.Count); winapp .git folders $(@($gitInfo | Where-Object winappRepo).Count); git log in workspace exit $(@($gitLog)[0].exit)."
