# chomp.setup

Scripts that set up machines for chomp work.

## TL;DR

Pick the script for the machine and job, open its README, and paste the one-line command from its TL;DR.

| Script | Machine | What it does |
| --- | --- | --- |
| [macos/github-runner](macos/github-runner/README.md) | Mac | Installs a self-hosted GitHub Actions runner |
| [linux/github-runner](linux/github-runner/README.md) | Linux (systemd) | Installs a self-hosted GitHub Actions runner |
| [windows/github-runner](windows/github-runner/README.md) | Windows | Installs a self-hosted GitHub Actions runner |
| [macos/m4pro-48gb](macos/m4pro-48gb/README.md) | MacBook Pro M4 Pro, 48 GB | Sets up a local AI coding workstation |
| [windows/powershell](windows/powershell/README.md) | Windows 11 | Trims Windows for development and gaming |

## GitHub runners

All three runner scripts work the same way:

- They ask for anything they need. `--force` (`-Force` on Windows) uses the defaults instead.
- They check the machine, the software and your GitHub permissions before changing anything. Each problem is listed with why it matters and how to fix it.
- `--check` runs only the checks, and `--uninstall` removes the runner.

chomp's workflows pick runners by label: `self-hosted` plus `macOS`/`ARM64`, `Windows`/`X64` or `Linux`. GitHub adds those labels automatically.
