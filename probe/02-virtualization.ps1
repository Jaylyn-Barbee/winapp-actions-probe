# Can this runner host a disposable VM? Checks the CPU flags, Hyper-V, Windows Sandbox, and actually starts
# a Hyper-V guest and a Hyper-V-isolated container, because "the feature is installed" doesn't prove it runs.
Import-Module "$PSScriptRoot\Probe.psm1" -Force
$r = [ordered]@{}
$cpu = @(Get-CimInstance Win32_Processor)[0]
$r.cpuVirtualizationFirmwareEnabled = $cpu.VirtualizationFirmwareEnabled
$r.cpuVmMonitorModeExtensions = $cpu.VMMonitorModeExtensions
$r.cpuSlat = $cpu.SecondLevelAddressTranslationExtensions
$r.hypervisorPresent = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
$r.systeminfoHyperV = @((systeminfo.exe 2>$null) | Select-String -Pattern 'Hyper-V|hypervisor|Virtualization' | ForEach-Object { $_.Line.Trim() })
$r.bcdHypervisor = @((bcdedit /enum '{current}' 2>$null) | Select-String -Pattern 'hypervisor' | ForEach-Object { $_.Line.Trim() })

$features = [ordered]@{}
foreach ($f in 'Microsoft-Hyper-V-All', 'Microsoft-Hyper-V', 'Microsoft-Hyper-V-Hypervisor', 'Containers', 'Containers-DisposableClientVM', 'VirtualMachinePlatform', 'HypervisorPlatform', 'Microsoft-Windows-Subsystem-Linux') {
    $s = Get-WindowsOptionalFeature -Online -FeatureName $f -ErrorAction SilentlyContinue
    $features[$f] = if ($s) { [string]$s.State } else { 'absent' }
}
$r.optionalFeatures = $features
if (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue) {
    $r.serverFeatures = @(Get-WindowsFeature -Name Hyper-V, Containers -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name)=$($_.InstallState)" })
}
$r.services = @(foreach ($s in 'vmms', 'vmcompute', 'CmService', 'docker') { $svc = Get-Service $s -ErrorAction SilentlyContinue; if ($svc) { "$s=$($svc.Status)" } else { "$s=absent" } })

# Windows Sandbox: the feature, its exe, and the Store app that provides the wsb command.
$r.sandbox = [ordered]@{
    exe = Test-Path "$env:windir\System32\WindowsSandbox.exe"
    wsbOnPath = [bool](Get-Command wsb -ErrorAction SilentlyContinue)
    storePackage = @(Get-AppxPackage -Name '*WindowsSandbox*' -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) $($_.Version)" })
    enableAttempt = Invoke-Check 'enable' { $o = Enable-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -All -NoRestart -ErrorAction Stop; "RestartNeeded=$($o.RestartNeeded)" }
}

# A Hyper-V guest with no disk: if it reaches Running, this VM can host nested VMs.
$r.hyperVGuest = Invoke-Check 'vm' {
    if (-not (Get-Command New-VM -ErrorAction SilentlyContinue)) { throw 'no Hyper-V PowerShell module' }
    $vm = New-VM -Name 'probe-vm' -MemoryStartupBytes 512MB -Generation 2 -NoVHD -ErrorAction Stop
    try {
        Start-VM $vm -ErrorAction Stop
        Start-Sleep -Seconds 8
        $state = (Get-VM -Name 'probe-vm').State
        "state=$state"
    } finally { Stop-VM -Name 'probe-vm' -TurnOff -Force -ErrorAction SilentlyContinue; Remove-VM -Name 'probe-vm' -Force -ErrorAction SilentlyContinue }
}

# A Hyper-V-isolated Windows container: another disposable-VM boundary that needs nested virtualization.
$r.hyperVContainer = Invoke-Check 'container' {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw 'docker is not installed on this image' }
    $o = Join-Path $env:RUNNER_TEMP 'docker.out'
    $p = Start-Process docker -ArgumentList 'run', '--rm', '--isolation=hyperv', 'mcr.microsoft.com/windows/nanoserver:ltsc2022', 'cmd', '/c', 'ver' -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError "$o.err"
    if (-not $p.WaitForExit(900000)) { $p.Kill($true); throw 'timed out after 15 min' }
    $text = ((Get-Content $o -Raw) + (Get-Content "$o.err" -Raw)).Trim()
    if ($p.ExitCode -ne 0) { throw "exit $($p.ExitCode): $text" }
    $text
}

Save-Result 'virtualization' $r
$r | ConvertTo-Json -Depth 6 | Write-Host
