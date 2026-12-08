# Does this runner give a desktop the benchmark's UI checks can use? Session, lock state, foreground,
# real keyboard input, screen capture, and the same `winapp ui` commands the apps harness runs.
Import-Module "$PSScriptRoot\Probe.psm1" -Force
Initialize-Win32
$build = Get-Content (Join-Path $PSScriptRoot '..\out\build.json') -Raw | ConvertFrom-Json
$shots = Join-Path $PSScriptRoot '..\out\screens'; New-Item -ItemType Directory -Force $shots | Out-Null
$r = [ordered]@{}
$sess = 0; [void][Probe.Win32]::ProcessIdToSessionId([uint32]$PID, [ref]$sess)
$r.session = [ordered]@{
    thisProcess = $sess
    activeConsole = [Probe.Win32]::WTSGetActiveConsoleSessionId()
    explorer = @(Get-Process explorer -ErrorAction SilentlyContinue | ForEach-Object SessionId)
    userInteractive = [Environment]::UserInteractive
    queryUser = @((query user 2>&1) | ForEach-Object { "$_".Trim() })
}
$r.inputDesktop = [Probe.Win32]::InputDesktopName()
$r.foregroundPidAtStart = [Probe.Win32]::ForegroundPid()
$r.foregroundProcessAtStart = (Get-Process -Id $r.foregroundPidAtStart -ErrorAction SilentlyContinue).ProcessName
# Experiment: on windows-11-arm a web-app host (WWAHost, for example a first-sign-in screen) held the foreground in
# earlier runs, and no other window could take it. Close it and see whether focus then works.
if ($r.foregroundProcessAtStart -eq 'WWAHost') {
    $wwa = Get-Process -Id $r.foregroundPidAtStart -ErrorAction SilentlyContinue
    $r.wwaHostApp = try { ((Get-CimInstance Win32_Process -Filter "ProcessId=$($wwa.Id)").CommandLine) } catch { $null }
    Stop-Process -Id $wwa.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    $r.closedForegroundHolder = $true
    $r.foregroundProcessAfterClose = (Get-Process -Id ([Probe.Win32]::ForegroundPid()) -ErrorAction SilentlyContinue).ProcessName
}
$r.idleMsAtStart = [Probe.Win32]::IdleMs()
$r.screen = "$([Probe.Win32]::GetSystemMetrics(0))x$([Probe.Win32]::GetSystemMetrics(1))"
$desk = Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue
$r.screenSaver = [ordered]@{ active = $desk.ScreenSaveActive; secure = $desk.ScreenSaverIsSecure; timeoutSeconds = $desk.ScreenSaveTimeOut }
$r.lockPolicyInactivitySeconds = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).InactivityTimeoutSecs
$r.monitorTimeout = @((powercfg /query SCHEME_CURRENT SUB_VIDEO VIDEOIDLE 2>$null) | Select-String 'Current AC Power Setting Index' | ForEach-Object { $_.Line.Trim() })

$app = Start-Process $build.unpackagedExe -PassThru
$win = Get-WindowOf $app.Id
$r.appWindow = $win
if ($win) {
    $r.setForegroundWindow = [Probe.Win32]::SetForegroundWindow([IntPtr]$win.hwnd)
    Start-Sleep -Milliseconds 500
    $r.foregroundIsAppAfterSet = ([Probe.Win32]::ForegroundPid() -eq $app.Id)
    $r.screenCopy = Measure-ScreenRegion $win.hwnd (Join-Path $shots "$env:PROBE_LABEL-screen-copy.png")
    $r.uiaTyping = Invoke-Uia 'type' $app.Id 'typed by probe 42'
    $r.uiaTypingArrived = [bool]($r.uiaTyping.value -match 'typed by probe 42')

    # The benchmark harness drives apps with these commands (published winapp v0.8.0).
    $wa = [ordered]@{}
    $wa.screenshot = Invoke-Winapp @('ui', 'screenshot', '-a', "$($app.Id)", '-o', (Join-Path $shots "$env:PROBE_LABEL-winapp-screenshot.png"))
    $wa.focus = Invoke-Winapp @('ui', 'focus', 'Probe text', '-a', "$($app.Id)")
    $wa.foregroundIsAppAfterWinappFocus = ([Probe.Win32]::ForegroundPid() -eq $app.Id)
    $wa.getFocused = Invoke-Winapp @('ui', 'get-focused', '-a', "$($app.Id)")
    $wa.sendKeys = Invoke-Winapp @('ui', 'send-keys', 'winapp typed', '--target', 'Probe text', '-a', "$($app.Id)", '--verbatim', '--via', 'send-input')
    $after = Invoke-Uia 'read' $app.Id
    $wa.sendKeysArrived = [bool]($after.value -match 'winapp typed')
    $wa.valueAfter = $after.value
    $r.winappUi = $wa
}
Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
Save-Result 'desktop' $r
$r | ConvertTo-Json -Depth 6 | Write-Host
