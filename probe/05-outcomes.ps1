# The apps benchmark's asked-for outcome checks (G4 to G7), on a tiny signed MSIX, using the harness's own
# probe functions (OutcomeProbes.psm1, copied unchanged from the benchmark).
#   G4 installs from file   G5 opens its file type   G6 shows a notification   G7 starts at sign-in
Import-Module "$PSScriptRoot\Probe.psm1" -Force
Import-Module "$PSScriptRoot\OutcomeProbes.psm1" -Force
Initialize-Win32
$build = Get-Content (Join-Path $PSScriptRoot '..\out\build.json') -Raw | ConvertFrom-Json
$stopApp = { Get-Process ProbeApp -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500 }
$r = [ordered]@{}

# --- G4: trust the signer as a teammate would, install, find it in Start, start it from there ---
$g4 = [ordered]@{}
$g4.trust = Invoke-Check 'trust' { Import-Certificate -FilePath $build.cer -CertStoreLocation Cert:\LocalMachine\TrustedPeople -ErrorAction Stop | Out-Null; 'ok' }
$g4.install = Invoke-Check 'install' { Add-AppxPackage -Path $build.msix -ErrorAction Stop; 'ok' }
$pkg = Get-AppxPackage -Name WinappProbe.App -ErrorAction SilentlyContinue
$g4.installed = [bool]$pkg
if ($pkg) {
    $aumid = "$($pkg.PackageFamilyName)!App"
    $g4.aumid = $aumid
    $g4.startEntry = @(try { Get-StartApps -ErrorAction Stop | Where-Object AppID -eq $aumid | ForEach-Object Name } catch { "Get-StartApps failed: $($_.Exception.Message)" })
    $g4.launch = Invoke-Check 'launch' {
        $appPid = [int][Probe.Launcher]::Activate($aumid, '')
        $w = Get-WindowOf $appPid
        Start-Sleep -Seconds 5
        [ordered]@{ pid = $appPid; window = $w; aliveAfter5s = [bool](Get-Process -Id $appPid -ErrorAction SilentlyContinue) }
    }
    $g4.pass = [bool](($g4.startEntry -contains 'Winapp Probe') -and $g4.launch.ok -and $g4.launch.value.window -and $g4.launch.value.aliveAfter5s)
    & $stopApp
}
$r.G4 = $g4

if ($pkg) {
    # --- G5: open a new file of the app's type; the app's window must show the file's text ---
    $g5 = [ordered]@{}
    New-Item -ItemType Directory -Force 'C:\winapp-probe' | Out-Null
    $text = "probe file $([guid]::NewGuid())"
    $file = "C:\winapp-probe\note-$(Get-Random).wprobe"; Set-Content $file $text -NoNewline
    Initialize-Activation
    $g5.openWithHandlers = @([WinappBench.Activation]::Handlers('.wprobe'))
    $g5.activateForFile = Invoke-Check 'open' {
        # As in the harness (installer-guest.ps1): file activation first; packaged desktop apps refuse it, so then
        # open the file the way "Open with" in File Explorer does.
        $before = @(Get-Process ProbeApp -ErrorAction SilentlyContinue | ForEach-Object Id)
        $via = 'file activation'; $p = $null; $activationError = $null
        try { $p = [int][WinappBench.Activation]::OpenFile($aumid, $file) }
        catch { $activationError = $_.Exception.Message.Trim(); $via = 'open with: ' + [WinappBench.Activation]::OpenWith($file, 'Winapp Probe') }
        for ($i = 0; $i -lt 40 -and -not $p; $i++) { Start-Sleep -Milliseconds 500; $p = (Get-Process ProbeApp -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id } | Select-Object -First 1).Id }
        if (-not $p) { throw "no app process after '$via'" }
        [void](Get-WindowOf $p)
        $read = Invoke-Uia 'read' $p
        [ordered]@{ pid = $p; via = $via; activationError = $activationError; windowText = $read.value; showsFileText = ($read.value -eq $text) }
    }
    & $stopApp
    $g5.shellOpen = Invoke-Check 'shell' {
        $before = @(Get-Process ProbeApp -ErrorAction SilentlyContinue | ForEach-Object Id)
        Start-Process $file
        $p = $null; for ($i = 0; $i -lt 40 -and -not $p; $i++) { Start-Sleep -Milliseconds 500; $p = Get-Process ProbeApp -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id } | Select-Object -First 1 }
        if (-not $p) { throw 'double-click equivalent (ShellExecute) did not start the app' }
        [void](Get-WindowOf $p.Id)
        $read = Invoke-Uia 'read' $p.Id
        [ordered]@{ pid = $p.Id; showsFileText = ($read.value -eq $text) }
    }
    $g5.pass = [bool]($g5.activateForFile.ok -and $g5.activateForFile.value.showsFileText)
    & $stopApp
    $r.G5 = $g5

    # --- G6: the app raises a toast; it must appear in the user's notification history ---
    $g6 = [ordered]@{ toastsEnabled = (Test-ToastsEnabled); databaseExists = (Test-Path "$env:LOCALAPPDATA\Microsoft\Windows\Notifications\wpndatabase.db") }
    $poll = {
        param($since, $needle)
        $last = $null
        for ($i = 0; $i -lt 30; $i++) { $last = Get-NewToast -SinceFileTime $since -Contains $needle; if (@($last.matches).Count) { break }; Start-Sleep -Seconds 1 }
        $last
    }
    $since = [DateTime]::UtcNow.AddSeconds(-2).ToFileTimeUtc()
    $needle = "packaged $([guid]::NewGuid())"
    $g6.packagedSend = Invoke-Check 'send' { [void][Probe.Launcher]::Activate($aumid, "--toast `"$needle`""); 'sent' }
    $g6.packaged = & $poll $since $needle
    $since2 = [DateTime]::UtcNow.AddSeconds(-2).ToFileTimeUtc()
    $needle2 = "unpackaged $([guid]::NewGuid())"
    $ps51 = @"
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
`$x = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
`$t = `$x.GetElementsByTagName('text'); [void]`$t.Item(0).AppendChild(`$x.CreateTextNode('Winapp probe')); [void]`$t.Item(1).AppendChild(`$x.CreateTextNode('$needle2'))
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe').Show([Windows.UI.Notifications.ToastNotification]::new(`$x))
"@
    $g6.unpackagedSend = (& powershell.exe -NoProfile -Command $ps51 2>&1 | Out-String).Trim()
    $g6.unpackaged = & $poll $since2 $needle2
    $g6.pass = [bool](@($g6.packaged.matches).Count)
    & $stopApp
    $r.G6 = $g6

    # --- G7: find the sign-in entries and start each the way Windows does at sign-in ---
    $g7 = [ordered]@{}
    $entries = @(Get-SignInEntry -PackageNames WinappProbe.App)
    $task = $entries | Where-Object source -eq 'startup-task' | Select-Object -First 1
    $g7.startupTask = $task
    if ($task) { $g7.startupTaskStart = Start-SignInEntry -Entry $task -Roots @($pkg.InstallLocation) }
    & $stopApp
    $exe = $build.unpackagedExe
    $g7.runKeyExisted = Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (-not $g7.runKeyExisted) { New-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Force | Out-Null }
    New-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name WinappProbeRun -Value "`"$exe`"" -Force | Out-Null
    $run = @(Get-SignInEntry) | Where-Object { $_.name -like '*WinappProbeRun' } | Select-Object -First 1
    $g7.runKey = $run
    if ($run) { $g7.runKeyStart = Start-SignInEntry -Entry $run -Roots @(Split-Path $exe) }
    & $stopApp
    $g7.logonTaskRegister = Invoke-Check 'task' {
        Register-ScheduledTask -TaskName WinappProbeLogon -Trigger (New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME") -Action (New-ScheduledTaskAction -Execute $exe) -Force -ErrorAction Stop | Out-Null; 'ok'
    }
    $lt = @(Get-SignInEntry) | Where-Object { $_.name -like '*WinappProbeLogon' } | Select-Object -First 1
    $g7.logonTask = $lt
    if ($lt) { $g7.logonTaskStart = Start-SignInEntry -Entry $lt -Roots @(Split-Path $exe) }
    $g7.pass = [bool]($task -and $task.enabled -and $g7.startupTaskStart.alive)
    & $stopApp
    $r.G7 = $g7
}
Save-Result 'outcomes' $r
$r | ConvertTo-Json -Depth 8 | Write-Host
