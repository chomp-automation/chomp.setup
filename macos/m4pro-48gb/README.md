# install-local-ai.sh (MacBook Pro, M4 Pro, 48 GB)

## TL;DR

Requirements:

- Apple Silicon Mac with 48 GB RAM, on macOS 15 (Sequoia) or newer.
- At least 100 GB free disk space (150 GB recommended).
- A normal Terminal session as your regular user (not `sudo`).

Paste this into Terminal. It downloads the script to `~/chomp-setup` and runs it:

```bash
mkdir -p ~/chomp-setup && curl -fsSL https://raw.githubusercontent.com/chomp-automation/chomp.setup/main/macos/m4pro-48gb/install-local-ai.sh -o ~/chomp-setup/install-local-ai.sh && bash ~/chomp-setup/install-local-ai.sh
```

When it finishes, start the server in one terminal and the coding agent in another:

```bash
~/.local/bin/qwen-server
cd /path/to/repo && ~/.local/bin/qwen-code
```

Or run both with one command:

```bash
/path/to/chomp.setup/macos/m4pro-48gb/run-now.sh [/path/to/repo]
```

How `run-now.sh` works:

1. Starts `qwen-server` in the background and writes its output to `~/.local/share/qwen-local/server.log`.
2. Waits up to 4 minutes for the server to answer on port 8000 (or `LOCAL_AI_PORT`). It stops with an error if the server exits or the port is already in use.
3. Opens `qwen-code` in the folder you pass in, or in the current folder if you pass none, and keeps the terminal on the agent.
4. When you exit the agent or press Ctrl+C, it stops the server and anything the server started, then exits.

Set `LOCAL_AI_BIN` if the launchers are not in `~/.local/bin`, and `LOCAL_AI_WAIT` to wait longer than 4 minutes. The details are below.

install-local-ai.sh sets up a private, local AI coding workstation: the Qwen4 35B-A3B model served by oMLX on `127.0.0.1`, with OpenCode as the coding agent.

## What it installs

- **Prerequisites:** Apple Command Line Tools and Homebrew, if they are missing.
- **Inference:** [oMLX](https://github.com/jundot/omlx), and the `mlx-community/Qwen4-35B-A3B-oQ4e-mtp` model (about 20 GB) in `~/.omlx/models`.
- **Metal kernels:** oMLX's precompiled GPU kernels, taken from the official release that matches the installed version and checked against its published checksum. No Xcode needed. On an M4 Pro (20-core GPU) they read new prompts 68–75% faster; writing speed stays about the same.
- **Dev tools:** opencode, uv, node, jq, ripgrep, fd, git, gh, tree-sitter. Optional: semgrep, gitleaks, trivy.
- **MCP tools (installed but disabled):** Serena, Playwright MCP, and Context7 (remote).
- **Model settings:** 512K context (set for both oMLX and OpenCode), 8K max output, MTP speculative decoding on, in `~/.omlx/model_settings.json`. The existing file is backed up first. A new prompt near 100K tokens takes about 2.5 minutes to read with the Metal kernels, or about 4 to 5 without them (follow-up messages reuse the cache and start in seconds), then replies at about 60 tokens a second. Prompts near 512K are untested and expected to be very tight on 48 GB of memory; if they stall or fail, lower both limits to 262144 (256K).
- **Metal memory limit:** macOS caps GPU-wired memory at 75% of RAM by default (36 GB on a 48 GB Mac), which makes oMLX's prefill guard reject very long prompts. The script raises the cap to RAM minus 6 GB (42 GB on this profile) with a LaunchDaemon that re-applies it at every boot, and sets oMLX's custom guard ceiling 1 GB below it in `~/.omlx/settings.json` (backed up first). OpenCode's automatic compaction keeps 25% of the context window free, so it compacts near 393K tokens, before the guard ceiling.
- **Launchers:** `~/.local/bin/qwen-server` and `~/.local/bin/qwen-code`.
- **OpenCode TUI setting:** `~/.config/opencode/cli.json` gets `session.grouping: "none"` and `session.verbosity: "high"` so every file write shows as its own expanded diff in the transcript, plus `diffs.view: "unified"` so changes stack top-to-bottom with green/red line colors instead of a side-by-side split, and `Ctrl+X V` bound to cycle transcript verbosity as a manual override. An existing file is merged and backed up, not overwritten.

## How it runs

1. Checks the machine (Apple Silicon, macOS 15+, RAM, disk, port free, no oMLX already running) before installing anything.
2. Installs the tools, adds the Metal kernels and downloads the model. The download resumes if you rerun the script.
3. Writes the oMLX and OpenCode config files.
4. Starts a temporary server, then tests text generation and tool calling. The server stops when the script exits.

Set `LOCAL_AI_PORT=8001` to use a port other than 8000.

## Files

| Path | Contents |
| --- | --- |
| `~/.omlx/` | Models, SSD KV cache (up to 50 GB), `model_settings.json` |
| `~/.local/share/qwen-local/` | `opencode.json`, Playwright MCP, `server.log`, test output |
| `~/.local/bin/` | `qwen-server`, `qwen-code`, `serena` |
| `/Library/LaunchDaemons/ai.chomp.iogpu-wired-limit.plist` | Re-applies the raised Metal memory limit at every boot |

## Things to know

- The server only listens on `127.0.0.1` and serves one request at a time. `qwen-server` pins oMLX's memory guard to `aggressive`, which leaves less memory for other apps in exchange for longer prompts; the matching custom ceiling (41 GB on this profile) is `memory_guard_custom_ceiling_gb` in `~/.omlx/settings.json`. If the Mac runs short of memory, change the tier to `balanced` in `~/.local/bin/qwen-server` or lower the ceiling. oMLX saves any `--memory-guard` flag you pass by hand as its new default.
- Upgrading or reinstalling oMLX with Homebrew removes the Metal kernels. Stop the server and rerun `install-local-ai.sh` to add them back. To check them while the server runs: `curl -s localhost:8000/api/status | jq '.custom_kernels[].available'` should print `true` five times.
- To enable an MCP tool, set `"disabled": false` for it in `~/.local/share/qwen-local/opencode.json`.
- If the tool-call test prints a warning, check `tool-test.json` and `server.log` before using the agent on real work.
- The script is safe to rerun. It does not change macOS swap. It does raise the Metal memory limit (see above); other apps get less RAM headroom while the server runs. Use Activity Monitor to watch memory pressure.
- To undo the raised Metal limit: `sudo launchctl bootout system/ai.chomp.iogpu-wired-limit && sudo rm /Library/LaunchDaemons/ai.chomp.iogpu-wired-limit.plist && sudo sysctl iogpu.wired_limit_mb=0`, then reset `memory_guard_custom_ceiling_gb` in `~/.omlx/settings.json`. The higher limit does not speed up this model; it trades memory for other apps in exchange for longer prompts.
