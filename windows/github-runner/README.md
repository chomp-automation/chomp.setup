# Install-GitHubRunner.ps1

## TL;DR

Requirements:

- Windows 10 or 11 (x64 or ARM64), with 5 GB free.
- A PowerShell window opened as **Administrator** (right-click Start, then Terminal (Admin)).
- [GitHub CLI](https://cli.github.com) (`winget install --id GitHub.cli`). The script offers to log you in.
- You are an owner of the organization (or an admin of the repository).

Paste this into the elevated PowerShell window. It downloads the script to `%USERPROFILE%\chomp-setup`, runs it, and asks a few questions:

```powershell
$dir = "$env:USERPROFILE\chomp-setup"; New-Item -ItemType Directory -Force -Path $dir | Out-Null; irm https://raw.githubusercontent.com/chomp-automation/chomp.setup/main/windows/github-runner/Install-GitHubRunner.ps1 -OutFile "$dir\Install-GitHubRunner.ps1"; powershell -ExecutionPolicy Bypass -File "$dir\Install-GitHubRunner.ps1"
```

Add `-Force` to skip the questions and use the defaults. Add `-Check` to only check the machine. The details are below.

Install-GitHubRunner.ps1 registers this machine as a self-hosted GitHub Actions runner and runs it as a Windows service that starts at boot.

## How it runs

1. **Asks** for the organization, whether it's for the whole organization or one repository, the runner name, extra labels, the runner group, and which Windows account the service runs as. Press Enter to accept the default shown in brackets.
2. **Checks everything first** and changes nothing until every check passes. Each problem is listed with why it matters and how to fix it.
3. **Shows a summary** and asks you to confirm.
4. **Downloads** the latest runner from GitHub and verifies its checksum.
5. **Registers** the runner and installs it as a Windows service.
6. **Waits** until GitHub shows the runner as online.

## What it checks

- **This machine:** it's Windows on x64 or ARM64, PowerShell is running as Administrator, PowerShell 5.1+, 5 GB free, and no runner already installed in the folder.
- **Software:** `gh` is installed, and GitHub can be reached.
- **GitHub:** `gh` is logged in, the token has the `admin:org` scope (`repo` for one repository), you are an owner (or repository admin), GitHub issues a registration token, the runner name isn't taken, and the runner group exists.
- **Warnings only:** the runner group allows public repositories, or tools chomp's Windows release job needs are missing (`git`, Python 3.13+, Visual Studio C++ build tools). Use `-Strict` to make these failures.

When it can, it offers to fix the problem on the spot: logging in to `gh`, adding the missing token scope, or replacing a runner that already has the same name.

## Parameters

| Parameter | Default | Meaning |
| --- | --- | --- |
| `-Org` | `chomp-automation` | GitHub organization |
| `-Repo` | (none) | Register to one repository instead of the whole organization |
| `-Name` | computer name | Runner name |
| `-Labels a,b` | (none) | Extra labels. `self-hosted`, `Windows` and `X64`/`ARM64` are always added. |
| `-Group` | `Default` | Organization runner group |
| `-Dir` | `C:\actions-runner\<org>` | Install folder |
| `-ServiceCredential` | NETWORK SERVICE | Windows account the service runs as, for example `(Get-Credential)` |
| `-Replace` | off | Replace a runner with the same name |
| `-Force`, `-f` | off | Ask nothing. Use the defaults and answer yes, including to replace. |
| `-Strict` | off | Treat missing build tools as failures |
| `-Check` | off | Run the checks only |
| `-Uninstall` | off | Remove the runner from GitHub and this machine |

Any value you pass as a parameter is not asked again. `RUNNER_ORG` also sets the organization.

Exit codes: `0` success, `2` missing software, `3` GitHub permissions, `4` machine state, `64` bad input.

## Things to know

- By default the service runs as NETWORK SERVICE, which only sees tools installed for all users. Install tools machine-wide (the fix commands use `--scope machine`), or run the service as your own account.
- To remove the runner: `powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\chomp-setup\Install-GitHubRunner.ps1" -Uninstall`
- The script is safe to rerun. Use `-Replace` (or answer yes) to reinstall over an existing runner.
