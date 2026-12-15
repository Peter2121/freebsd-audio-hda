<#
  collect-audio-info.ps1 - Windows side data collection for FreeBSD bug 275332
  (Conexant CX8070 / Intel Comet Lake HDA on ThinkPad E15 Gen1).

  Collects (read-only, nothing is changed):
    * which driver stack drives the HDA controller (Microsoft HDAudBus vs.
      Intel Smart Sound Technology bus) and the codec (Conexant/Synaptics vs.
      Microsoft generic), versions, INF files
    * the driver registry keys (Conexant drivers keep codec tuning, pin
      overrides, power/idle settings there - these show what Windows does
      that FreeBSD does not)
    * device power data (D-states), Fast Startup setting, recent PnP/Power events

  Run in an elevated PowerShell:
     powershell -ExecutionPolicy Bypass -File .\collect-audio-info.ps1
  Result: Desktop\hda-windows-<timestamp>.zip  - copy it to the FreeBSD side.
#>

$ErrorActionPreference = 'Continue'
$ts  = Get-Date -Format 'yyyyMMdd-HHmmss'
$out = Join-Path ([Environment]::GetFolderPath('Desktop')) "hda-windows-$ts"
New-Item -ItemType Directory -Path $out -Force | Out-Null
Start-Transcript -Path (Join-Path $out 'transcript.txt') | Out-Null

function Save($name, $obj) {
    $obj | Out-String -Width 400 | Set-Content -Encoding UTF8 (Join-Path $out $name)
}

# ---- 1. system ---------------------------------------------------------
Save 'system.txt' @(
    (Get-CimInstance Win32_ComputerSystem | Format-List Manufacturer, Model, SystemFamily, SystemSKUNumber),
    (Get-CimInstance Win32_BIOS | Format-List SMBIOSBIOSVersion, ReleaseDate),
    (Get-CimInstance Win32_OperatingSystem | Format-List Caption, Version, BuildNumber, LastBootUpTime)
)
$hb = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction SilentlyContinue
Add-Content (Join-Path $out 'system.txt') "HiberbootEnabled (Fast Startup) = $($hb.HiberbootEnabled)"

# ---- 2. audio related devices -------------------------------------------
$pattern = 'VEN_8086&DEV_02C8|HDAUDIO|INTELAUDIO|VEN_14F1|SUBSYS_17AA507|INT343|INTC'
$devs = Get-PnpDevice | Where-Object {
    $_.InstanceId -match $pattern -or
    ($_.Class -in @('MEDIA','AudioEndpoint','SoftwareComponent','Extension') -and
     $_.FriendlyName -match 'audio|sound|conexant|synaptics|senary|smart sound|display audio|dolby|waves')
}
Save 'devices-list.txt' ($devs | Sort-Object Class, FriendlyName |
    Format-Table Status, Class, FriendlyName, InstanceId -AutoSize -Wrap)

$keys = 'DEVPKEY_Device_HardwareIds','DEVPKEY_Device_CompatibleIds','DEVPKEY_Device_Service',
        'DEVPKEY_Device_Driver','DEVPKEY_Device_DriverInfPath','DEVPKEY_Device_DriverInfSection',
        'DEVPKEY_Device_DriverProvider','DEVPKEY_Device_DriverVersion','DEVPKEY_Device_DriverDate',
        'DEVPKEY_Device_Parent','DEVPKEY_Device_Children','DEVPKEY_Device_LocationInfo',
        'DEVPKEY_Device_PowerData','DEVPKEY_Device_ProblemCode','DEVPKEY_Device_UpperFilters',
        'DEVPKEY_Device_LowerFilters'
$infs = @{}
$sb = New-Object System.Text.StringBuilder
foreach ($d in $devs) {
    [void]$sb.AppendLine("==== $($d.FriendlyName)  [$($d.InstanceId)]  class=$($d.Class) status=$($d.Status)")
    foreach ($k in $keys) {
        $p = Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $k -ErrorAction SilentlyContinue
        if ($p -and $p.Data) {
            $val = $p.Data
            if ($k -eq 'DEVPKEY_Device_PowerData' -and $val -is [byte[]]) {
                # CM_POWER_DATA: Size(4) MostRecentPowerState(4) Capabilities(4) D1Lat D2Lat D3Lat
                # PowerStateMapping[7](28) DeepestSystemWake(4)
                $cur = [BitConverter]::ToInt32($val, 4)
                $val = "MostRecentPowerState=D$($cur - 1) (raw $cur) bytes=" + (($val | ForEach-Object { $_.ToString('x2') }) -join ' ')
            }
            if ($val -is [array]) { $val = $val -join ' | ' }
            [void]$sb.AppendLine(("  {0,-34} {1}" -f $k, $val))
            if ($k -eq 'DEVPKEY_Device_DriverInfPath') { $infs[$p.Data] = 1 }
            if ($k -eq 'DEVPKEY_Device_Driver') {
                $rk = "HKLM\SYSTEM\CurrentControlSet\Control\Class\$($p.Data)"
                $fn = 'reg-class-' + ($p.Data -replace '[{}\\]', '_') + '.reg'
                & reg.exe export $rk (Join-Path $out $fn) /y | Out-Null
            }
        }
    }
    $ek = "HKLM\SYSTEM\CurrentControlSet\Enum\$($d.InstanceId)"
    $fn = 'reg-enum-' + ($d.InstanceId -replace '[\\&{}]', '_') + '.reg'
    if ($fn.Length -gt 150) { $fn = $fn.Substring(0, 150) + '.reg' }
    & reg.exe export $ek (Join-Path $out $fn) /y | Out-Null
}
$sb.ToString() | Set-Content -Encoding UTF8 (Join-Path $out 'devices-detail.txt')

# ---- 3. INF files + interesting lines -----------------------------------
$infDir = Join-Path $out 'inf'
New-Item -ItemType Directory -Path $infDir -Force | Out-Null
foreach ($i in $infs.Keys) {
    $src = Join-Path $env:windir "INF\$i"
    if (Test-Path $src) { Copy-Item $src $infDir }
}
Get-ChildItem $infDir -Filter *.inf -ErrorAction SilentlyContinue |
    Select-String -Pattern 'verb|pinconfig|reset|eapd|idle|powersetting|D3|amp|gpio|1F86|507[9A]|beep|pop|click|squeal|noise' |
    ForEach-Object { "$($_.Filename):$($_.LineNumber): $($_.Line.Trim())" } |
    Set-Content -Encoding UTF8 (Join-Path $out 'inf-keywords.txt')

# ---- 4. drivers / services ----------------------------------------------
& pnputil.exe /enum-drivers > (Join-Path $out 'pnputil-drivers.txt') 2>&1
& driverquery.exe /v /fo csv > (Join-Path $out 'driverquery.csv') 2>&1
Save 'services-audio.txt' (Get-Service | Where-Object {
    $_.Name -match 'audio|hdaud|intcaud|sst|conexant|cx|syn|senary|dolby|waves' -or
    $_.DisplayName -match 'audio|sound' } | Format-Table Status, Name, DisplayName -AutoSize)

# ---- 5. recent events ----------------------------------------------------
try {
    $ev = Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = (Get-Date).AddDays(-7) } -ErrorAction Stop |
        Where-Object { $_.ProviderName -match 'HDAudio|Audio|Kernel-PnP|Kernel-Power|Kernel-Boot|Display|igfx' } |
        Select-Object -First 500 TimeCreated, ProviderName, Id, LevelDisplayName, Message
    Save 'events-system.txt' ($ev | Format-List)
} catch { Save 'events-system.txt' "Get-WinEvent failed: $_" }

Stop-Transcript | Out-Null
$zip = "$out.zip"
Compress-Archive -Path "$out\*" -DestinationPath $zip -Force
Write-Host "Done: $zip"
