# What machine this job got: image, OS, edition, hardware, tools. The fingerprint is what a release run would pin.
Import-Module "$PSScriptRoot\Probe.psm1" -Force
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$cpu = @(Get-CimInstance Win32_Processor)[0]
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$tool = { param($cmd, $a) try { ((& $cmd @a 2>$null) | Select-Object -First 1) -as [string] } catch { $null } }
$r = [ordered]@{
    label = $env:PROBE_LABEL
    imageOS = $env:ImageOS
    imageVersion = $env:ImageVersion
    runnerName = $env:RUNNER_NAME
    runnerArch = $env:RUNNER_ARCH
    osCaption = $os.Caption
    productType = @{ 1 = 'workstation (client)'; 2 = 'domain controller'; 3 = 'server' }[[int]$os.ProductType]
    editionId = $cv.EditionID
    installationType = $cv.InstallationType
    displayVersion = $cv.DisplayVersion
    build = "$($cv.CurrentBuild).$($cv.UBR)"
    cpu = $cpu.Name.Trim()
    logicalProcessors = $cs.NumberOfLogicalProcessors
    memoryGb = [Math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    model = $cs.Model
    systemDriveFreeGb = [Math]::Round((Get-PSDrive C).Free / 1GB, 1)
    user = $id.Name
    isAdmin = ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    uacEnableLua = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).EnableLUA
    timeZone = (Get-TimeZone).Id
    culture = (Get-Culture).Name
    dotnetSdks = @(& dotnet --list-sdks 2>$null)
    pwsh = $PSVersionTable.PSVersion.ToString()
    node = & $tool node @('--version')
    git = & $tool git @('--version')
    copilotOnPath = [bool](Get-Command copilot -ErrorAction SilentlyContinue)
    wingetOnPath = [bool](Get-Command winget -ErrorAction SilentlyContinue)
    storeInstalled = $(try { [bool](Get-AppxPackage -Name Microsoft.WindowsStore -ErrorAction Stop) } catch { "error: $($_.Exception.Message)" })
    appxModule = Get-AppxMode
    windowsSdkVersions = @(Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Directory -ErrorAction SilentlyContinue | Where-Object Name -match '^10\.' | ForEach-Object Name)
    imageMetadataFiles = @(foreach ($p in 'C:\imagedata.json', 'C:\image\imagedata.json', 'C:\software-report.md', 'C:\image\software-report.md') { if (Test-Path $p) { $p } })
}
$r.fingerprint = ($r.imageOS, $r.imageVersion, $r.build, $r.editionId, $r.runnerArch) -join '|'
Save-Result 'image' $r
$r | Format-List | Out-String | Write-Host
