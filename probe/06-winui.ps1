# The apps benchmark's own path: create a WinUI 3 app, build and launch it packaged with `winapp run`,
# then drive it with `winapp ui`. Uses the published winapp v0.8.0 and public NuGet packages only.
Import-Module "$PSScriptRoot\Probe.psm1" -Force
Initialize-Win32
$shots = Join-Path $PSScriptRoot '..\out\screens'; New-Item -ItemType Directory -Force $shots | Out-Null
$r = [ordered]@{}
$sw = [Diagnostics.Stopwatch]::StartNew()
$dir = Join-Path $env:RUNNER_TEMP 'ProbeWinUI'
$r.new = Invoke-Winapp @('new', '--name', 'ProbeWinUI', '--output', $dir, '--use-defaults') 900
$r.newSeconds = [int]$sw.Elapsed.TotalSeconds
if ($r.new.exit -eq 0) {
    $sw.Restart()
    $r.run = Invoke-Winapp @('run', $dir, '--detach', '--json', '--devtools', 'off') 1200
    if ($r.run.exit -ne 0 -and "$($r.run.stderr)$($r.run.stdout)" -match 'devtools') { $r.run = Invoke-Winapp @('run', $dir, '--detach', '--json') 1200 }
    $r.runSeconds = [int]$sw.Elapsed.TotalSeconds
    $m = [regex]::Match("$($r.run.stdout)", '"(?:pid|processId)"\s*:\s*(\d+)', 'IgnoreCase')
    if ($m.Success) {
        $appPid = [int]$m.Groups[1].Value
        $r.pid = $appPid
        $w = Get-WindowOf $appPid 60
        $r.window = $w
        if ($w) {
            [void][Probe.Win32]::SetForegroundWindow([IntPtr]$w.hwnd)
            Start-Sleep -Seconds 2
            $r.screenCopy = Measure-ScreenRegion $w.hwnd (Join-Path $shots "$env:PROBE_LABEL-winui-screen-copy.png")
        }
        $r.screenshot = Invoke-Winapp @('ui', 'screenshot', '-a', "$appPid", '-o', (Join-Path $shots "$env:PROBE_LABEL-winui-winapp.png"))
        $r.inspect = Invoke-Winapp @('ui', 'inspect', '-a', "$appPid")
        if ($r.inspect.stdout.Length -gt 4000) { $r.inspect.stdout = $r.inspect.stdout.Substring(0, 4000) + ' …' }
        Start-Sleep -Seconds 5
        $r.aliveAfter5s = [bool](Get-Process -Id $appPid -ErrorAction SilentlyContinue)
        Stop-Process -Id $appPid -Force -ErrorAction SilentlyContinue
    }
}
$r.pass = [bool]($r.window -and $r.aliveAfter5s -and $r.screenshot.exit -eq 0)
Save-Result 'winui' $r
$r | ConvertTo-Json -Depth 6 | Write-Host
