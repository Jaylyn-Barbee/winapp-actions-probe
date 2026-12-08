# One row per question, written to the job summary and out\summary.json.
Import-Module "$PSScriptRoot\Probe.psm1" -Force
$out = Join-Path $PSScriptRoot '..\out'
$read = { param($n) $p = Join-Path $out "$n.json"; if (Test-Path $p) { Get-Content $p -Raw | ConvertFrom-Json } }
$img = & $read 'image'; $virt = & $read 'virtualization'; $desk = & $read 'desktop'; $oc = & $read 'outcomes'; $wu = & $read 'winui'
$yn = { param($v) if ($null -eq $v) { 'not run' } elseif ($v) { 'yes' } else { 'no' } }
Initialize-Win32
$rows = [ordered]@{
    'Image' = "$($img.imageOS) $($img.imageVersion), $($img.osCaption) build $($img.build), $($img.logicalProcessors) cores, $($img.memoryGb) GB"
    'Hyper-V guest starts' = "$(& $yn $virt.hyperVGuest.ok) $($virt.hyperVGuest.value)$($virt.hyperVGuest.error)"
    'Hyper-V isolated container runs' = "$(& $yn $virt.hyperVContainer.ok) $($virt.hyperVContainer.error)"
    'Windows Sandbox feature' = "$($virt.optionalFeatures.'Containers-DisposableClientVM'); enable: $($virt.sandbox.enableAttempt.value)$($virt.sandbox.enableAttempt.error); wsb on PATH: $($virt.sandbox.wsbOnPath)"
    'Desktop unlocked (input desktop)' = "$($desk.inputDesktop); screen $($desk.screen); session $($desk.session.thisProcess)"
    'Window drawn on screen' = & $yn $desk.screenCopy.looksDrawn
    'App can take foreground' = & $yn $desk.foregroundIsAppAfterSet
    'Foreground holder at start (closed if WWAHost)' = "$($desk.foregroundProcessAtStart)$(if ($desk.closedForegroundHolder) { " closed; then $($desk.foregroundProcessAfterClose); app: $($desk.wwaHostApp)" })"
    'Real keyboard input arrives (SendKeys)' = & $yn $desk.uiaTypingArrived
    'winapp ui screenshot' = & $yn ($desk.winappUi.screenshot.exit -eq 0)
    'winapp ui send-keys arrives' = & $yn $desk.winappUi.sendKeysArrived
    'G4 MSIX installs, in Start, launches' = & $yn $oc.G4.pass
    'G5 opens its file type' = & $yn $oc.G5.pass
    'G6 packaged toast in history' = & $yn $oc.G6.pass
    'G6 unpackaged toast in history' = & $yn ([bool]@($oc.G6.unpackaged.matches).Count)
    'G7 startup task registered and starts' = & $yn $oc.G7.pass
    'WinUI app: winapp new + run + ui' = & $yn $wu.pass
    'Idle ms at end / input desktop at end' = "$([Probe.Win32]::IdleMs()) / $([Probe.Win32]::InputDesktopName())"
}
$md = "### $env:PROBE_LABEL`n`n| Question | Answer |`n|---|---|`n" + (($rows.GetEnumerator() | ForEach-Object { "| $($_.Key) | $("$($_.Value)".Replace('|', '/').Replace("`n", ' ')) |" }) -join "`n")
if ($env:GITHUB_STEP_SUMMARY) { $md | Add-Content $env:GITHUB_STEP_SUMMARY }
Save-Result 'summary' ([ordered]@{ label = $env:PROBE_LABEL; fingerprint = $img.fingerprint; rows = $rows })
Write-Host $md
