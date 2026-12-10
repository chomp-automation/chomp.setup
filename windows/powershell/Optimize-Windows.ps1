<#
.SYNOPSIS
  Trims Windows 11 for low-resource development/gaming use.
  - Disables Microsoft Defender protections (via policy + MpPreference)
  - Disables non-essential / telemetry / Xbox services and scheduled tasks
  - Removes Xbox & built-in gaming apps
  - Disables Game DVR, Edge background/startup boost, startup apps
  - Switches to High Performance power plan

  Run from an elevated PowerShell:
    powershell -ExecutionPolicy Bypass -File .\Optimize-Windows.ps1 [-DisablePrinting] [-DisableBluetooth]

  The original state is saved (first run only) to wintune-backup.json next to this script.
  Use Restore-Windows.ps1 to revert. Removed apps must be reinstalled from the Microsoft Store.
#>
[CmdletBinding()]
param(
    [switch]$DisablePrinting,
    [switch]$DisableBluetooth,
    [string]$BackupPath
)
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $BackupPath) { $BackupPath = Join-Path $ScriptDir 'wintune-backup.json' }

$ErrorActionPreference = 'Continue'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Run this script from an elevated (Administrator) PowerShell.' }

Start-Transcript -Path (Join-Path $ScriptDir("optimize-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))) | Out-Null

function Write-Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Set-RegValue($path, $name, $value, $type = 'DWord') {
    if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
    New-ItemProperty -Path $path -Name $name -Value $value -PropertyType $type -Force | Out-Null
}

# ---------------------------------------------------------------- configuration
$services = @(
    # performance / telemetry / diagnostics
    'SysMain','WSearch','DiagTrack','dmwappushservice','MapsBroker','lfsvc','RetailDemo',
    'WerSvc','PcaSvc','TrkWks','DPS','WdiSystemHost','WdiServiceHost','Fax','wisvc',
    'WMPNetworkSvc','PhoneSvc','SEMgrSvc',
    # Xbox / gaming
    'XblAuthManager','XblGameSave','XboxNetApiSvc','XboxGipSvc','BcastDVRUserService','GameInputSvc',
    # Defender (WinDefend/WdNisSvc/Sense are OS-protected; attempted, failures reported)
    'WinDefend','WdNisSvc','Sense'
)
if ($DisablePrinting)  { $services += 'Spooler','PrintNotify' }
if ($DisableBluetooth) { $services += 'bthserv','BTAGService','BthAvctpSvc' }

$taskFolders = @(
    '\Microsoft\Windows\Application Experience\',
    '\Microsoft\Windows\Customer Experience Improvement Program\',
    '\Microsoft\Windows\Windows Defender\',
    '\Microsoft\XblGameSave\'
)
$taskNames = @('StartCN','StartDVR')   # AMD Radeon Software / ReLive autostart (root folder)

$startupItems = @(
    @{ Hive = 'HKLM'; Name = 'SecurityHealth' },
    @{ Hive = 'HKCU'; Name = 'OneDrive' }
)
# Edge auto-launch entry name has a per-install hash
Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -ErrorAction SilentlyContinue |
    ForEach-Object { $_.PSObject.Properties.Name } | Where-Object { $_ -like 'MicrosoftEdgeAutoLaunch*' } |
    ForEach-Object { $startupItems += @{ Hive = 'HKCU'; Name = $_ } }

$appxPatterns = @(
    'Microsoft.GamingApp','Microsoft.XboxGamingOverlay','Microsoft.XboxSpeechToTextOverlay',
    'Microsoft.XboxIdentityProvider','Microsoft.Xbox.TCUI','Microsoft.XboxApp',
    'Microsoft.MicrosoftSolitaireCollection','Microsoft.GamingServices'
)

$approvedKey = @{
    HKLM = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
    HKCU = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
}

# ---------------------------------------------------------------- backup (first run only)
Write-Step 'Backup'
if (Test-Path $BackupPath) {
    Write-Host "Backup already exists, keeping original: $BackupPath"
} else {
    $backup = [ordered]@{ Created = (Get-Date).ToString('s'); Services = @{}; Startup = @(); Tasks = @(); PowerScheme = $null }
    foreach ($s in ($services + 'Spooler','PrintNotify','bthserv','BTAGService','BthAvctpSvc' | Select-Object -Unique)) {
        $p = "HKLM:\SYSTEM\CurrentControlSet\Services\$s"
        if (Test-Path $p) { $backup.Services[$s] = (Get-ItemProperty $p -Name Start -ErrorAction SilentlyContinue).Start }
    }
    foreach ($i in $startupItems) {
        $v = (Get-ItemProperty $approvedKey[$i.Hive] -Name $i.Name -ErrorAction SilentlyContinue).($i.Name)
        $backup.Startup += @{ Hive = $i.Hive; Name = $i.Name; Value = $(if ($v) { [int[]]$v } else { $null }) }
    }
    foreach ($f in $taskFolders) {
        Get-ScheduledTask -TaskPath $f -ErrorAction SilentlyContinue | ForEach-Object {
            $backup.Tasks += @{ Path = $_.TaskPath; Name = $_.TaskName; State = "$($_.State)" } }
    }
    foreach ($n in $taskNames) {
        Get-ScheduledTask -TaskPath '\' -TaskName $n -ErrorAction SilentlyContinue | ForEach-Object {
            $backup.Tasks += @{ Path = $_.TaskPath; Name = $_.TaskName; State = "$($_.State)" } }
    }
    if ((powercfg /getactivescheme) -match '([0-9a-f]{8}-[0-9a-f-]{27})') { $backup.PowerScheme = $Matches[1] }
    $backup | ConvertTo-Json -Depth 5 | Set-Content -Path $BackupPath -Encoding UTF8
    Write-Host "Saved: $BackupPath"
}

# ---------------------------------------------------------------- Defender
Write-Step 'Microsoft Defender'
if ((Get-MpComputerStatus -ErrorAction SilentlyContinue).IsTamperProtected) {
    Write-Warning 'Tamper Protection is ON. Turn it off in Windows Security > Virus & threat protection settings, then re-run.'
}
try {
    Set-MpPreference -DisableRealtimeMonitoring $true -DisableBehaviorMonitoring $true -DisableIOAVProtection $true `
        -DisableScriptScanning $true -DisableBlockAtFirstSeen $true -MAPSReporting Disabled `
        -SubmitSamplesConsent NeverSend -DisableArchiveScanning $true -ScanScheduleDay Never -ErrorAction Stop
    Write-Host 'MpPreference: protections disabled'
} catch { Write-Warning "Set-MpPreference: $($_.Exception.Message)" }

$def = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'
Set-RegValue $def 'DisableAntiSpyware' 1
Set-RegValue $def 'DisableAntiVirus' 1
Set-RegValue $def 'DisableRoutinelyTakingAction' 1
Set-RegValue "$def\Real-Time Protection" 'DisableRealtimeMonitoring' 1
Set-RegValue "$def\Real-Time Protection" 'DisableBehaviorMonitoring' 1
Set-RegValue "$def\Real-Time Protection" 'DisableOnAccessProtection' 1
Set-RegValue "$def\Real-Time Protection" 'DisableScanOnRealtimeEnable' 1
Set-RegValue "$def\Real-Time Protection" 'DisableIOAVProtection' 1
Set-RegValue "$def\Spynet" 'SpynetReporting' 0
Set-RegValue "$def\Spynet" 'SubmitSamplesConsent' 2
Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications' 'DisableNotifications' 1
Write-Host 'Defender policy keys set'

# ---------------------------------------------------------------- services
Write-Step 'Services'
foreach ($s in $services) {
    $p = "HKLM:\SYSTEM\CurrentControlSet\Services\$s"
    if (-not (Test-Path $p)) { Write-Host "  skip (not present): $s"; continue }
    try {
        try { Set-ItemProperty -Path $p -Name Start -Value 4 -ErrorAction Stop }
        catch {   # some services deny direct registry writes but accept the SCM API
            $null = sc.exe config $s start= disabled
            if ($LASTEXITCODE -ne 0) { throw "sc.exe failed ($LASTEXITCODE)" }
        }
        Stop-Service -Name $s -Force -NoWait -ErrorAction SilentlyContinue
        # per-user instances (e.g. BcastDVRUserService_xxxx)
        Get-Service "${s}_*" -ErrorAction SilentlyContinue | Stop-Service -Force -NoWait -ErrorAction SilentlyContinue
        Write-Host "  disabled: $s" -ForegroundColor Green
    } catch { Write-Host "  protected by Windows, left as-is: $s" -ForegroundColor Yellow }
}

# ---------------------------------------------------------------- scheduled tasks
Write-Step 'Scheduled tasks'
$tasks = @()
foreach ($f in $taskFolders) { $tasks += Get-ScheduledTask -TaskPath $f -ErrorAction SilentlyContinue }
foreach ($n in $taskNames)   { $tasks += Get-ScheduledTask -TaskPath '\' -TaskName $n -ErrorAction SilentlyContinue }
foreach ($t in $tasks) {
    try { Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
          Write-Host "  disabled: $($t.TaskPath)$($t.TaskName)" -ForegroundColor Green }
    catch { Write-Host "  could not disable: $($t.TaskPath)$($t.TaskName)" -ForegroundColor Yellow }
}

# ---------------------------------------------------------------- startup apps
Write-Step 'Startup apps'
$disabledBytes = [byte[]](3,0,0,0,0,0,0,0,0,0,0,0)
foreach ($i in $startupItems) {
    Set-RegValue $approvedKey[$i.Hive] $i.Name $disabledBytes 'Binary'
    Write-Host "  disabled at startup: $($i.Name)" -ForegroundColor Green
}

# ---------------------------------------------------------------- Edge background
Write-Step 'Edge background / startup boost'
Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0
Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
Write-Host '  Edge will no longer run in the background after it is closed'

# ---------------------------------------------------------------- Xbox / gaming
Write-Step 'Xbox & gaming apps'
foreach ($pat in $appxPatterns) {
    Get-AppxPackage -AllUsers -Name $pat -ErrorAction SilentlyContinue | ForEach-Object {
        try { Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction Stop
              Write-Host "  removed: $($_.Name)" -ForegroundColor Green }
        catch { Write-Host "  could not remove $($_.Name): $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq $pat | ForEach-Object {
        Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null
        Write-Host "  deprovisioned (won't reinstall for new users): $pat" -ForegroundColor Green
    }
}
# Game DVR / Game Bar capture
Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
Write-Host '  Game DVR disabled'

# ---------------------------------------------------------------- power plan
Write-Step 'Power plan'
$hp = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$list = powercfg /list
$guid = if ($list -match $hp) { $hp } else {
    $out = powercfg -duplicatescheme $hp
    if ("$out" -match '([0-9a-f]{8}-[0-9a-f-]{27})') { $Matches[1] }
}
if ($guid) { powercfg /setactive $guid; Write-Host "  active: $(powercfg /getactivescheme)" -ForegroundColor Green }
else { Write-Warning 'High Performance plan not available on this system' }

Write-Step 'Done - reboot to apply everything'
Stop-Transcript | Out-Null
