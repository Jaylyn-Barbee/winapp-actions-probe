# Builds the probe app (self-contained, so it needs no .NET on the machine) and packs it as a signed MSIX,
# with the Windows SDK Build Tools version the benchmark pins.
Import-Module "$PSScriptRoot\Probe.psm1" -Force
$ErrorActionPreference = 'Stop'
$arch = Get-ProbeArch
$work = Join-Path $env:RUNNER_TEMP 'probe-build'
New-Item -ItemType Directory -Force $work | Out-Null
$r = [ordered]@{ arch = $arch }
$sw = [Diagnostics.Stopwatch]::StartNew()

$publish = Join-Path $work 'publish'
& dotnet publish "$PSScriptRoot\ProbeApp\ProbeApp.csproj" -c Release -r "win-$arch" --self-contained -o $publish --nologo -v q
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed ($LASTEXITCODE)" }
$r.publishSeconds = [int]$sw.Elapsed.TotalSeconds

$sdkVersion = '10.0.28000.2957'
$nupkg = Join-Path $work 'buildtools.zip'
Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.buildtools/$sdkVersion/microsoft.windows.sdk.buildtools.$sdkVersion.nupkg" -OutFile $nupkg
Expand-Archive $nupkg (Join-Path $work 'buildtools') -Force
$tool = {
    param($name)
    $all = @(Get-ChildItem (Join-Path $work 'buildtools') -Recurse -Filter $name)
    ($all | Where-Object { $_.Directory.Name -eq $arch } | Select-Object -First 1) ?? ($all | Where-Object { $_.Directory.Name -eq 'x64' } | Select-Object -First 1)
}
$makeappx = (& $tool 'makeappx.exe').FullName
$signtool = (& $tool 'signtool.exe').FullName
$r.buildTools = @{ version = $sdkVersion; makeappx = $makeappx; signtool = $signtool }

$layout = Join-Path $work 'layout'
Copy-Item $publish $layout -Recurse -Force
(Get-Content "$PSScriptRoot\package\AppxManifest.xml" -Raw).Replace('{ARCH}', $arch) | Set-Content (Join-Path $layout 'AppxManifest.xml') -Encoding utf8
New-Item -ItemType Directory -Force (Join-Path $layout 'Assets') | Out-Null
Add-Type -AssemblyName System.Drawing
foreach ($a in @(@('StoreLogo', 50), @('Square150x150Logo', 150), @('Square44x44Logo', 44))) {
    $bmp = New-Object System.Drawing.Bitmap $a[1], $a[1]
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::SteelBlue); $g.Dispose()
    $bmp.Save((Join-Path $layout "Assets\$($a[0]).png"), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}
$msix = Join-Path $work 'WinappProbe.msix'
& $makeappx pack /d $layout /p $msix /o | Out-Null
if ($LASTEXITCODE -ne 0) { throw "makeappx failed ($LASTEXITCODE)" }

# A throwaway self-signed certificate, like the dev certificate a teammate would be asked to trust.
$cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=WinappProbe' -KeyUsage DigitalSignature -FriendlyName 'Winapp probe' `
    -CertStoreLocation Cert:\CurrentUser\My -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}')
$pw = ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force
$pfx = Join-Path $work 'probe.pfx'; $cer = Join-Path $work 'probe.cer'
Export-PfxCertificate -Cert $cert -FilePath $pfx -Password $pw | Out-Null
Export-Certificate -Cert $cert -FilePath $cer | Out-Null
& $signtool sign /fd SHA256 /f $pfx /p ([Net.NetworkCredential]::new('', $pw).Password) $msix | Out-Null
if ($LASTEXITCODE -ne 0) { throw "signtool failed ($LASTEXITCODE)" }

$r.msix = $msix; $r.cer = $cer; $r.unpackagedExe = Join-Path $publish 'ProbeApp.exe'
$r.totalSeconds = [int]$sw.Elapsed.TotalSeconds
Save-Result 'build' $r
$r | Format-List | Out-String | Write-Host
