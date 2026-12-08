#Requires -Version 7.4
<#
.SYNOPSIS
    Collects one hosted trial's results for upload: the shard zip run.ps1 wrote, plus the run folder's logs, screenshots,
    judge output and the agent's app source (no build output). Removes the Copilot token from every file first, because
    workflow artifacts in a public repository are public. Refuses to finish if the token is still anywhere.
.EXAMPLE
    $env:WINAPP_BENCH_SECRET = '<token>'; pwsh benchmarks\actions\export-trial.ps1 -Out export
#>
param(
    [Parameter(Mandatory)][string]$Out,
    [string]$BenchHome = 'C:\winapp-bench'
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
Get-ChildItem (Join-Path $BenchHome 'out') -Filter *.zip -ErrorAction SilentlyContinue | Copy-Item -Destination $Out
$runs = Join-Path $BenchHome 'runs'
if (Test-Path $runs) {
    # Build output and packages are large and carry nothing the comparison needs.
    $skipDirs = @('bin', 'obj', '.vs', 'node_modules', 'packages', 'AppPackages', 'AppX')
    robocopy $runs (Join-Path $Out 'runs') /E /XD @skipDirs /XF *.dll *.exe *.pdb *.msix *.msixbundle *.appx *.nupkg *.winmd /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Copying the run folder failed (robocopy exit $LASTEXITCODE)." }
    # robocopy exits 1 to 7 on success; don't let that become this script's exit code.
    $global:LASTEXITCODE = 0
}

$secret = $env:WINAPP_BENCH_SECRET
if (-not $secret) { Write-Host 'No token in this job; nothing to remove.'; exit 0 }
$forms = @([Text.Encoding]::UTF8.GetBytes($secret), [Text.Encoding]::Unicode.GetBytes($secret))
function Test-Contains([byte[]]$Data) {
    # Latin-1 maps every byte to one character, so a byte search becomes a string search.
    $text = [Text.Encoding]::Latin1.GetString($Data)
    foreach ($f in $forms) { if ($text.Contains([Text.Encoding]::Latin1.GetString($f), [StringComparison]::Ordinal)) { return $true } }
    return $false
}
$redacted = 0; $removed = 0
foreach ($file in Get-ChildItem $Out -Recurse -File) {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    if (-not (Test-Contains $bytes)) { continue }
    if ($file.Extension -in '.zip') {
        # A zip compresses its content, so the token can't be found in it this way: check it after extracting.
        continue
    }
    if ($bytes -notcontains 0) {
        [IO.File]::WriteAllText($file.FullName, ([Text.Encoding]::UTF8.GetString($bytes)).Replace($secret, '<redacted>'))
        $redacted++
    } else { Remove-Item $file.FullName -Force; $removed++ }
}
# The shard zip: check its files, and rebuild it without the token if any has it.
foreach ($zip in Get-ChildItem $Out -Filter *.zip -File) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "export-$PID-$($zip.BaseName)"
    Expand-Archive $zip.FullName $tmp -Force
    $hit = @(Get-ChildItem $tmp -Recurse -File | Where-Object { Test-Contains ([IO.File]::ReadAllBytes($_.FullName)) })
    foreach ($h in $hit) { [IO.File]::WriteAllText($h.FullName, ([IO.File]::ReadAllText($h.FullName)).Replace($secret, '<redacted>')); $redacted++ }
    if ($hit) { Remove-Item $zip.FullName; Compress-Archive -Path (Join-Path $tmp '*') -DestinationPath $zip.FullName }
    Remove-Item $tmp -Recurse -Force
}
$left = @(Get-ChildItem $Out -Recurse -File | Where-Object { $_.Extension -ne '.zip' -and (Test-Contains ([IO.File]::ReadAllBytes($_.FullName))) })
if ($left) { throw "The token is still in $($left.Count) file(s); not uploading." }
Write-Host "Removed the token from $redacted file(s) and deleted $removed binary file(s) that contained it."
exit 0
