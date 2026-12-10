# Optimize-Windows.ps1

## TL;DR

Requirements:

- Windows 11, with Windows PowerShell 5.1 (included by default).
- A PowerShell window opened as **Administrator** (right-click Start, then Terminal (Admin) or Windows PowerShell (Admin)).
- Internet access, to download the script from GitHub.
- Tamper Protection turned off in Windows Security, if you want the Defender changes to apply.

Paste this into the elevated PowerShell window. It downloads the script to `%USERPROFILE%\chomp-setup`, so the backup file stays with it, and runs it:

```powershell
$dir = "$env:USERPROFILE\chomp-setup"; New-Item -ItemType Directory -Force -Path $dir | Out-Null; irm https://raw.githubusercontent.com/chomp-automation/chomp.setup/main/windows/powershell/Optimize-Windows.ps1 -OutFile "$dir\Optimize-Windows.ps1"; powershell -ExecutionPolicy Bypass -File "$dir\Optimize-Windows.ps1"
```

Add `-DisablePrinting` or `-DisableBluetooth` to the last command if you want those too. Reboot when it finishes. The details are below.

## What it does

Optimize-Windows.ps1 uninstalls and reconfigures a new Windows 11 machine to remove things that bog it down. It is meant for low-resource development and gaming machines.

## What it changes

- **Microsoft Defender:** turns off real-time, behavior, IOAV and script scanning, cloud reporting and sample submission, and sets the matching policy keys. Tamper Protection must be turned off first or the script warns and the change may not apply.
- **Services:** disables telemetry, diagnostics and search indexing (for example DiagTrack, SysMain, WSearch, WerSvc) and Xbox and gaming services. Optional extras: `-DisablePrinting` (Spooler) and `-DisableBluetooth`.
- **Scheduled tasks:** disables the Application Experience, Customer Experience Improvement Program, Windows Defender and Xbox game save task folders, plus the AMD StartCN and StartDVR tasks.
- **Startup apps:** disables SecurityHealth and OneDrive at sign-in, and the Edge auto-launch entry for the current user.
- **Microsoft Edge:** turns off startup boost and running in the background after it is closed.
- **Xbox and built-in gaming apps:** uninstalls Gaming App, Xbox Game Bar overlays, Xbox Identity Provider, Xbox app, Solitaire and Gaming Services, and removes them from the system image so new users do not get them.
- **Game DVR:** turns off Game DVR and app capture.
- **Power plan:** switches to the High Performance plan.

Before changing anything, the first run saves the original state (service start types, startup entries, scheduled task states and the active power plan) to `wintune-backup.json` next to the script. Later runs keep that original backup. A transcript log is also written next to the script.

## Usage

Run from an elevated (Administrator) PowerShell window:

```powershell
powershell -ExecutionPolicy Bypass -File .\Optimize-Windows.ps1 [-DisablePrinting] [-DisableBluetooth]
```

Reboot afterwards to apply everything.

## Things to know

- The script disables Microsoft Defender. Only run it on a machine where you accept that the machine has no built-in antivirus protection afterwards.
- Removed apps have to be reinstalled from the Microsoft Store if you want them back.
- Some services are protected by Windows and cannot be changed. The script reports these and leaves them as they are.
- The backup file records the original settings, but this repository does not include a restore script. Reverting the changes is a manual step.
