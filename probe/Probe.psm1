# Shared helpers for the probe scripts. Every probe writes out\<name>.json and never throws on a
# failed check: a failure is a recorded answer, not a broken probe.

$script:OutDir = Join-Path $PSScriptRoot '..\out'
New-Item -ItemType Directory -Force $script:OutDir | Out-Null

# PowerShell 7 can't load the Appx module natively on some Windows Server builds; the Windows PowerShell
# compatibility session then provides Get-AppxPackage and Add-AppxPackage. Recorded, because the benchmark harness
# runs in PowerShell 7 and calls these commands.
$script:AppxMode = try { Import-Module Appx -Global -ErrorAction Stop -WarningAction SilentlyContinue; [void](Get-AppxPackage -Name 'none.probe' -ErrorAction Stop); 'native' }
catch { try { Import-Module Appx -UseWindowsPowerShell -Global -ErrorAction Stop -WarningAction SilentlyContinue; "compatibility session (native failed: $($_.Exception.Message))" } catch { "unavailable: $($_.Exception.Message)" } }
function Get-AppxMode { $script:AppxMode }

function Save-Result([string]$Name, $Value) {
    $Value | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $script:OutDir "$Name.json") -Encoding utf8
}

function Invoke-Check([string]$Name, [scriptblock]$Body) {
    # Runs one check; returns @{ ok; value | error; ms }.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { $v = & $Body; return [ordered]@{ ok = $true; value = $v; ms = $sw.ElapsedMilliseconds } }
    catch { return [ordered]@{ ok = $false; error = $_.Exception.Message; ms = $sw.ElapsedMilliseconds } }
}

function Get-ProbeArch { if ($env:RUNNER_ARCH -eq 'ARM64' -or $env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' } }

function Initialize-Win32 {
    if ('Probe.Win32' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
namespace Probe {
  public static class Win32 {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", SetLastError = true)] public static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool GetUserObjectInformation(IntPtr h, int index, StringBuilder info, int len, out int needed);
    [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO i);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [DllImport("kernel32.dll")] public static extern bool ProcessIdToSessionId(uint pid, out uint session);
    [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    // "Default" when the user's desktop takes input; "Winlogon" on the lock or sign-in screen; null when it can't be opened.
    public static string InputDesktopName() {
      IntPtr d = OpenInputDesktop(0, false, 0x0001);
      if (d == IntPtr.Zero) return null;
      try { var sb = new StringBuilder(256); int n; return GetUserObjectInformation(d, 2, sb, sb.Capacity, out n) ? sb.ToString() : null; }
      finally { CloseDesktop(d); }
    }
    public static long IdleMs() { var i = new LASTINPUTINFO(); i.cbSize = (uint)Marshal.SizeOf(i); GetLastInputInfo(ref i); return (long)(uint)Environment.TickCount - i.dwTime; }
    public static uint ForegroundPid() { uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); return pid; }
  }
  [ComImport, Guid("2e941141-7f97-4756-ba1d-9decde894a3d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAppActivation {
    [PreserveSig] int ActivateApplication([MarshalAs(UnmanagedType.LPWStr)] string aumid, [MarshalAs(UnmanagedType.LPWStr)] string args, int options, out uint pid);
  }
  [ComImport, Guid("45BA127D-10A8-46EA-8AB7-56EA9078943C")] class AppActivationManager { }
  public static class Launcher {
    // Starts a packaged app the way Start does, with arguments.
    public static uint Activate(string aumid, string args) {
      var m = (IAppActivation)new AppActivationManager(); uint pid;
      Marshal.ThrowExceptionForHR(m.ActivateApplication(aumid, args, 0, out pid)); return pid;
    }
  }
}
'@
}

function Get-WindowOf([int]$ProcessId, [int]$Seconds = 30) {
    # The first visible top-level window of the process, waiting up to $Seconds.
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if (-not $p) { return $null }
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) { return [pscustomobject]@{ hwnd = [int64]$p.MainWindowHandle; title = $p.MainWindowTitle } }
        Start-Sleep -Milliseconds 300
    }
    return $null
}

function Measure-ScreenRegion([int64]$Hwnd, [string]$SavePath) {
    # Copies the window's screen area, as a person would see it, and reports whether it holds a real picture.
    Add-Type -AssemblyName System.Drawing
    Initialize-Win32
    $r = New-Object Probe.Win32+RECT
    [void][Probe.Win32]::GetWindowRect([IntPtr]$Hwnd, [ref]$r)
    $w = [Math]::Max(1, $r.Right - $r.Left); $h = [Math]::Max(1, $r.Bottom - $r.Top)
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
    $colors = @{}
    for ($x = 0; $x -lt $w; $x += [Math]::Max(1, [int]($w / 40))) { for ($y = 0; $y -lt $h; $y += [Math]::Max(1, [int]($h / 30))) { $colors[$bmp.GetPixel($x, $y).ToArgb()] = 1 } }
    if ($SavePath) { $bmp.Save($SavePath, [System.Drawing.Imaging.ImageFormat]::Png) }
    $g.Dispose(); $bmp.Dispose()
    [ordered]@{ width = $w; height = $h; left = $r.Left; top = $r.Top; distinctSampledColors = $colors.Count; looksDrawn = ($colors.Count -gt 1) }
}

function Invoke-Uia([string]$Action, [int]$ProcessId, [string]$Text = '') {
    # UI Automation from Windows PowerShell 5.1, which always has the UIAutomationClient assemblies.
    $raw = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'uia.ps1') -Action $Action -ProcessId $ProcessId -Text $Text 2>&1 | Out-String
    try { return ($raw.Trim() -split "`r?`n" | Select-Object -Last 1 | ConvertFrom-Json) } catch { return [pscustomobject]@{ ok = $false; error = "uia.ps1 output: $raw" } }
}

function Get-Winapp {
    # The published winapp CLI (public GitHub release), for the same `winapp ui` commands the benchmark harness uses.
    $dir = Join-Path $env:RUNNER_TEMP 'winapp'
    $exe = Join-Path $dir 'winapp.exe'
    if (Test-Path $exe) { return $exe }
    $zip = Join-Path $env:RUNNER_TEMP 'winapp.zip'
    Invoke-WebRequest "https://github.com/microsoft/winappCli/releases/download/v0.8.0/winappcli-$(Get-ProbeArch).zip" -OutFile $zip
    Expand-Archive $zip $dir -Force
    $found = Get-ChildItem $dir -Recurse -Filter winapp.exe | Select-Object -First 1
    return $found.FullName
}

function Invoke-Winapp([string[]]$WinappArgs, [int]$TimeoutSeconds = 120) {
    $exe = Get-Winapp
    $o = Join-Path $env:RUNNER_TEMP "wa-$([guid]::NewGuid()).out"; $e = "$o.err"
    $quoted = ($WinappArgs | ForEach-Object { if ($_ -and $_ -notmatch '[\s"]') { $_ } else { '"' + ($_ -replace '"', '\"') + '"' } }) -join ' '
    $p = Start-Process -FilePath $exe -ArgumentList $quoted -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) { try { $p.Kill($true) } catch { }; return [ordered]@{ exit = 'timeout'; args = ($WinappArgs -join ' ') } }
    [ordered]@{ exit = $p.ExitCode; args = ($WinappArgs -join ' '); stdout = ((Get-Content $o -Raw) ?? '').Trim(); stderr = ((Get-Content $e -Raw) ?? '').Trim() }
}

Export-ModuleMember -Function *
