# UI Automation helper, run with Windows PowerShell 5.1. Prints one JSON line.
#   read: the text box's value       type: focus the text box and type -Text with SendKeys (real keyboard input)
param([ValidateSet('read', 'type')][string]$Action, [int]$ProcessId, [string]$Text)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);' -Name U -Namespace ProbeUia
function Out-Json($o) { $o | ConvertTo-Json -Compress -Depth 4 }
try {
    $root = [Windows.Automation.AutomationElement]::RootElement
    $cond = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ProcessIdProperty, $ProcessId)
    $win = $null
    for ($i = 0; $i -lt 40 -and -not $win; $i++) { $win = $root.FindFirst([Windows.Automation.TreeScope]::Children, $cond); if (-not $win) { Start-Sleep -Milliseconds 250 } }
    if (-not $win) { throw "no window for process $ProcessId" }
    $idCond = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::AutomationIdProperty, 'ProbeText')
    $box = $win.FindFirst([Windows.Automation.TreeScope]::Descendants, $idCond)
    if (-not $box) { throw 'no ProbeText element in the window' }
    $vp = $box.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
    if ($Action -eq 'type') {
        $box.SetFocus()
        Start-Sleep -Milliseconds 300
        $fgPid = 0; [void][ProbeUia.U]::GetWindowThreadProcessId([ProbeUia.U]::GetForegroundWindow(), [ref]$fgPid)
        $hasFocus = $box.Current.HasKeyboardFocus
        [System.Windows.Forms.SendKeys]::SendWait($Text)
        Start-Sleep -Milliseconds 500
        Out-Json @{ ok = $true; foregroundPid = $fgPid; foregroundIsApp = ($fgPid -eq $ProcessId); boxHadKeyboardFocus = $hasFocus; value = $vp.Current.Value }
    } else {
        Out-Json @{ ok = $true; value = $vp.Current.Value; windowName = $win.Current.Name }
    }
} catch { Out-Json @{ ok = $false; error = $_.Exception.Message } }
