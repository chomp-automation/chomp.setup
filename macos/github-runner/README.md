# install-github-runner.sh (macOS)

## TL;DR

Requirements:

- A Mac (Apple Silicon or Intel) on macOS 12 or newer, with 5 GB free.
- [GitHub CLI](https://cli.github.com) (`brew install gh`). The script offers to log you in.
- You are an owner of the organization (or an admin of the repository).
- A normal Terminal session as your regular user (not `sudo`).

Paste this into Terminal. It downloads the script to `~/chomp-setup`, runs it, and asks a few questions:

```bash
mkdir -p ~/chomp-setup && curl -fsSL https://raw.githubusercontent.com/chomp-automation/chomp.setup/main/macos/github-runner/install-github-runner.sh -o ~/chomp-setup/install-github-runner.sh && bash ~/chomp-setup/install-github-runner.sh
```

Add `--force` to skip the questions and use the defaults. Add `--check` to only check the machine. The details are below.

install-github-runner.sh registers this Mac as a self-hosted GitHub Actions runner and runs it as a service that starts when you log in.

## How it runs

1. **Asks** for the organization, whether it's for the whole organization or one repository, the runner name, extra labels and the runner group. Press Enter to accept the default shown in brackets.
2. **Checks everything first** and changes nothing until every check passes. Each problem is listed with why it matters and how to fix it.
3. **Shows a summary** and asks you to confirm.
4. **Downloads** the latest runner from GitHub and verifies its checksum.
5. **Registers** the runner and starts it as a login service (LaunchAgent).
6. **Waits** until GitHub shows the runner as online.

## What it checks

- **This Mac:** it's a Mac, not running under Rosetta, not running as root, macOS 12+, 5 GB free, and no runner already installed in the folder.
- **Software:** `curl`, `tar`, `shasum` and `gh` are installed, and GitHub can be reached.
- **GitHub:** `gh` is logged in, the token has the `admin:org` scope (`repo` for one repository), you are an owner (or repository admin), GitHub issues a registration token, the runner name isn't taken, and the runner group exists.
- **Warnings only:** the runner group allows public repositories, or tools chomp's macOS jobs need are missing (`git`, Python 3.13). Use `--strict` to make these failures.

When it can, it offers to fix the problem on the spot: logging in to `gh`, adding the missing token scope, or replacing a runner that already has the same name.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `--org NAME` | `chomp-automation` | GitHub organization |
| `--repo NAME` | (none) | Register to one repository instead of the whole organization |
| `--name NAME` | short hostname | Runner name |
| `--labels a,b` | (none) | Extra labels. `self-hosted`, `macOS` and `ARM64`/`X64` are always added. |
| `--group NAME` | `Default` | Organization runner group |
| `--dir PATH` | `~/actions-runner/<org>` | Install folder |
| `--replace` | off | Replace a runner with the same name |
| `-f`, `--force` | off | Ask nothing. Use the defaults and answer yes, including to replace. |
| `--strict` | off | Treat missing build tools as failures |
| `--check` | off | Run the checks only |
| `--uninstall` | off | Remove the runner from GitHub and this Mac |

Any value you pass as an option is not asked again. `RUNNER_ORG` also sets the organization.

Exit codes: `0` success, `2` missing software, `3` GitHub permissions, `4` machine state, `64` bad input.

## Things to know

- The service is a LaunchAgent, so it runs only while you are logged in. To keep a Mac available after restarts, turn on automatic login.
- Jobs run as your user and can see your Homebrew tools and files.
- To remove the runner: `bash ~/chomp-setup/install-github-runner.sh --uninstall`
- The script is safe to rerun. Use `--replace` (or answer yes) to reinstall over an existing runner.
