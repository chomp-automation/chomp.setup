#!/bin/bash
# Local Qwen4 coding workstation for Apple Silicon. Review before running.
set -euo pipefail
MODEL=Qwen4-35B-A3B-oQ4e-mtp
ROOT="$HOME/.omlx"
TOOLS="$HOME/.local/share/qwen-local"
PORT=${LOCAL_AI_PORT:-8000}
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
fail(){ echo "ERROR: $*" >&2; exit 1; }
step(){ printf '\n==> %s\n' "$*"; }
# True when every native Metal kernel group loads in the oMLX install that owns python $1.
kernels_active(){
  (cd / && "$1" -c 'import sys
from omlx.custom_kernels import native_kernel_status as s
v = s().values()
sys.exit(0 if v and all(k["available"] for k in v) else 1)') >/dev/null 2>&1
}
# Adds the precompiled Metal kernels from the official oMLX wheel of the same version, so full Xcode
# is not needed. They read new prompts about 70% faster. $1 is the python of the oMLX install.
add_metal_kernels(){
  local py=$1 ver tag dest tmp name url digest f
  if kernels_active "$py"; then echo 'Metal kernels are already active.'; return 0; fi
  ver=$("$py" -c 'from importlib.metadata import version; print(version("omlx"))') || return 1
  tag=$("$py" -c 'import sys; print("cp%d%d" % sys.version_info[:2])') || return 1
  dest=$(cd / && "$py" -c 'import omlx, os; print(os.path.join(os.path.dirname(omlx.__file__), "custom_kernels"))') || return 1
  tmp=$(mktemp -d) || return 1
  name="omlx-$ver-$tag-$tag-macosx_15_0_universal2.whl"
  curl -fsSL --retry 3 "https://api.github.com/repos/jundot/omlx/releases/tags/v$ver" -o "$tmp/release.json" \
    || { rm -rf "$tmp"; return 1; }
  url=$(jq -r --arg n "$name" '.assets[] | select(.name == $n) | .browser_download_url' "$tmp/release.json")
  digest=$(jq -r --arg n "$name" '.assets[] | select(.name == $n) | .digest // "" | ltrimstr("sha256:")' "$tmp/release.json")
  if [[ -z "$url" || ! "$digest" =~ ^[0-9a-f]{64}$ ]]; then
    echo "No verifiable $name in the oMLX release." >&2; rm -rf "$tmp"; return 1
  fi
  if ! curl -fsSL --retry 3 "$url" -o "$tmp/$name" \
    || ! echo "$digest  $tmp/$name" | shasum -a 256 -c - >/dev/null \
    || ! unzip -q "$tmp/$name" 'omlx/custom_kernels/*' -d "$tmp/wheel"; then
    echo 'Kernel download or checksum verification failed.' >&2; rm -rf "$tmp"; return 1
  fi
  for f in "$tmp"/wheel/omlx/custom_kernels/*/_ext*.so "$tmp"/wheel/omlx/custom_kernels/*/*.metallib; do
    [[ -f "$f" ]] || continue
    install -m 644 "$f" "$dest/$(basename "$(dirname "$f")")/" || { rm -rf "$tmp"; return 1; }
  done
  rm -rf "$tmp"
  kernels_active "$py"
}
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail 'Run natively on an Apple Silicon Mac (not Rosetta).'
[[ $EUID != 0 ]] || fail 'Run as your regular user, not sudo.'
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 1023 && PORT < 65536 )) || fail 'Invalid port.'
[[ $(sw_vers -productVersion | cut -d. -f1) -ge 15 ]] || fail 'oMLX requires macOS 15 (Sequoia) or newer.'
[[ $(sysctl -n hw.memsize) -ge 45000000000 ]] || fail 'This configuration targets at least 48 GB RAM.'
# Fail fast, before any long installs or downloads.
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  fail "Port $PORT is already in use. Stop the existing server or rerun with LOCAL_AI_PORT=8001."
fi
# Do not edit oMLX settings while another instance might write them.
if pgrep -f '[o]mlx serve' >/dev/null 2>&1; then fail 'Stop the existing oMLX server before continuing.'; fi
mkdir -p "$ROOT/models" "$ROOT/cache" "$TOOLS" "$HOME/.local/bin"
FREE=$(df -Pk "$ROOT" | awk 'NR==2 {print $4}')
[[ $FREE -ge 100000000 ]] || fail 'Keep at least 100 GB free before installing (150 GB recommended).'
if ! xcode-select -p >/dev/null 2>&1; then
  xcode-select --install || true
  fail 'Finish the Apple Command Line Tools installation, then rerun this script.'
fi
if ! command -v brew >/dev/null; then
  step 'Installing Homebrew (may request administrator password)'
  TMP=$(mktemp)
  curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$TMP"
  /bin/bash "$TMP"
  rm -f "$TMP"
fi
eval "$(brew shellenv)"
step 'Installing inference engine and developer tools'
brew update
brew tap jundot/omlx https://github.com/jundot/omlx
# Without --with-custom-kernel (which needs full Xcode) the formula asks for confirmation and cancels
# after 30 seconds, so answer it here. The kernels are added below.
echo y | brew install jundot/omlx/omlx --with-grammar
brew upgrade jundot/omlx/omlx
# The model's tokenizer imports xgrammar; rebuild an existing install that lacks it.
OMLX_PY="$(brew --prefix jundot/omlx/omlx)/libexec/bin/python"
"$OMLX_PY" -c 'import xgrammar' 2>/dev/null \
  || brew reinstall jundot/omlx/omlx --with-grammar
brew install opencode uv node jq ripgrep fd git gh tree-sitter
brew upgrade opencode
for pkg in semgrep gitleaks trivy; do
  brew install "$pkg" || echo "WARNING: optional tool $pkg failed to install."
done
step 'Adding Metal kernels (Homebrew upgrades and reinstalls of oMLX remove them)'
if add_metal_kernels "$OMLX_PY"; then
  echo 'Metal kernels active.'
else
  echo 'WARNING: Metal kernels are not active. The model still works, but reads new prompts much slower. Rerun this script to retry.'
fi
step 'Downloading model (resumes on rerun)'
uvx --from huggingface_hub hf download "mlx-community/$MODEL" --local-dir "$ROOT/models/$MODEL"
step 'Preparing MCP tools'
uv tool install --from git+https://github.com/oraios/serena serena-agent || echo 'WARNING: Serena install failed; retry with uv tool install.'
mkdir -p "$TOOLS/playwright"
npm install --prefix "$TOOLS/playwright" @playwright/mcp || echo 'WARNING: Playwright MCP install failed.'
step 'Re-checking for an existing server'
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  fail "Port $PORT is already in use. Stop the existing server or rerun with LOCAL_AI_PORT=8001."
fi
if pgrep -f '[o]mlx serve' >/dev/null 2>&1; then fail 'Stop the existing oMLX server before continuing.'; fi
# Config, launchers and logs written from here on are private to this user.
umask 077
step 'Writing model settings (backing up existing file)'
export MODEL ROOT TOOLS PORT
uv run --no-project --python 3.12 python - <<'PY'
import json, os, pathlib, shutil, time
p=pathlib.Path(os.environ['ROOT'])/'model_settings.json'
d=json.loads(p.read_text()) if p.exists() else {'version':4,'models':{}}
if p.exists(): shutil.copy2(p, p.with_name(p.name+'.bak.'+str(time.time_ns())))
m=d.setdefault('models',{}).setdefault(os.environ['MODEL'],{})
m.update(qwen4_ple_ssd_offload=True, max_context_window=524288, max_tokens=8192, mtp_enabled=True, vlm_mtp_enabled=False, dflash_enabled=False, specprefill_enabled=False, moe_expert_offload_enabled=False, trust_remote_code=True)
t=p.with_suffix('.tmp'); t.write_text(json.dumps(d,indent=2)+'\n'); t.replace(p)
PY
# macOS caps GPU-wired memory at 75% of RAM by default, which makes oMLX's prefill
# guard reject long prompts. Leave 6 GB for macOS and apps, and re-apply at boot.
step 'Raising the Metal memory limit (LaunchDaemon, survives reboots)'
WIRED_GB=$(( $(sysctl -n hw.memsize) / 1073741824 - 6 ))
(( WIRED_GB >= 36 )) || fail 'Refusing to raise the Metal limit: not enough RAM headroom.'
WIRED_MB=$(( WIRED_GB * 1024 ))
LABEL=ai.chomp.iogpu-wired-limit
TMP=$(mktemp)
cat > "$TMP" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/sbin/sysctl</string>
    <string>iogpu.wired_limit_mb=$WIRED_MB</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
PLIST
plutil -lint "$TMP" >/dev/null || { rm -f "$TMP"; fail 'Generated LaunchDaemon plist failed validation.'; }
sudo install -o root -g wheel -m 644 "$TMP" "/Library/LaunchDaemons/$LABEL.plist" || { rm -f "$TMP"; fail 'Could not install the LaunchDaemon (admin password required).'; }
rm -f "$TMP"
sudo launchctl bootout "system/$LABEL" 2>/dev/null || true
sudo launchctl bootstrap system "/Library/LaunchDaemons/$LABEL.plist" || fail 'Could not load the LaunchDaemon.'
# oMLX keeps its own safety ceiling in settings.json; back it up and raise it 1 GB
# below the kernel limit. Skipped when the file does not exist yet (fresh machine).
export WIRED_GB
uv run --no-project --python 3.12 python - <<'PY'
import json, os, pathlib, shutil, time
p=pathlib.Path(os.environ['ROOT'])/'settings.json'
if not p.exists():
    print('No oMLX settings.json yet; rerun this script after the first server start to set the guard ceiling.')
    raise SystemExit
d=json.loads(p.read_text())
shutil.copy2(p, p.with_name(p.name+'.bak.'+str(time.time_ns())))
mem=d.setdefault('memory',{})
mem['memory_guard_tier']='aggressive'
mem['memory_guard_custom_ceiling_gb']=float(os.environ['WIRED_GB'])-1
t=p.with_suffix('.tmp'); t.write_text(json.dumps(d,indent=2)+'\n'); t.replace(p)
PY
step 'Creating dedicated OpenCode configuration and launch commands'
# The served model is a vision-language model (oMLX reports model_type "vlm"),
# so OpenCode is told it accepts image input for screenshots and attachments.
# compaction.buffer 25% starts automatic compaction near 393K tokens, before
# oMLX's prefill memory guard reaches its ceiling on very large contexts.
uv run --no-project --python 3.12 python - <<'PY'
import json, os, pathlib
p=pathlib.Path(os.environ['TOOLS'])/'opencode.json'
d={'$schema':'https://opencode.ai/config.json','model':'qwenlocal/qwen4','providers':{'qwenlocal':{'name':'Local oMLX','package':'@opencode/ai/providers/openai-compatible','settings':{'baseURL':f"http://127.0.0.1:{os.environ['PORT']}/v1"},'models':{'qwen4':{'modelID':os.environ['MODEL'],'name':'Qwen4 local','capabilities':{'tools':True,'input':['text','image'],'output':['text']},'limit':{'context':524288,'output':8192}}}}},'compaction':{'auto':True,'buffer':'25%'},'mcp':{'servers':{'serena':{'type':'local','command':['serena','start-mcp-server','--context','agent','--project-from-cwd'],'disabled':True},'playwright':{'type':'local','command':[str(p.parent/'playwright/node_modules/.bin/playwright-mcp')],'disabled':True},'context7':{'type':'remote','url':'https://mcp.context7.com/mcp','disabled':True}}}}
p.write_text(json.dumps(d,indent=2)+'\n')
PY
# Show each write/edit as its own diff in the TUI transcript (Claude Code style),
# expanded by default and stacked top-to-bottom with green/red line colors instead
# of a side-by-side split. Bind Ctrl+X V to cycle transcript verbosity as a manual
# override.
step 'Configuring OpenCode TUI (un-grouped transcript)'
mkdir -p "$HOME/.config/opencode"
uv run --no-project --python 3.12 python - <<'PY'
import json, os, pathlib, shutil, time
p=pathlib.Path.home()/'.config/opencode/cli.json'
d=json.loads(p.read_text()) if p.exists() else {'$schema':'https://opencode.ai/v2/cli.json'}
if p.exists(): shutil.copy2(p, p.with_name(p.name+'.bak.'+str(time.time_ns())))
d.setdefault('$schema','https://opencode.ai/v2/cli.json')
s=d.setdefault('session',{})
s['grouping']='none'
s['verbosity']='high'
d.setdefault('diffs',{}).update(view='unified', wrap='word')
d.setdefault('keybinds',{})['session.verbosity.cycle']='<leader>v'
t=p.with_suffix('.tmp'); t.write_text(json.dumps(d,indent=2)+'\n'); t.replace(p)
PY
cat > "$HOME/.local/bin/qwen-server" <<SCRIPT
#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/bin:\$HOME/.local/bin:\$PATH"
exec omlx serve --model-dir "\$HOME/.omlx/models" --host 127.0.0.1 --port $PORT --paged-ssd-cache-dir "\$HOME/.omlx/cache" --paged-ssd-cache-max-size 50GB --max-concurrent-requests 1 --memory-guard aggressive
SCRIPT
# opencode.json sets the default model; OpenCode 2.x rejects --model before a subcommand.
cat > "$HOME/.local/bin/qwen-code" <<'SCRIPT'
#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
export OPENCODE_CONFIG="$HOME/.local/share/qwen-local/opencode.json"
exec opencode "$@"
SCRIPT
chmod 700 "$HOME/.local/bin/qwen-server" "$HOME/.local/bin/qwen-code"
step 'Starting temporary inference server for validation'
LOG="$TOOLS/server.log"
"$HOME/.local/bin/qwen-server" > "$LOG" 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT
URL="http://127.0.0.1:$PORT/v1"
READY=0
for i in $(seq 1 120); do
  kill -0 "$PID" 2>/dev/null || { tail -40 "$LOG"; fail 'oMLX exited.'; }
  if curl -fsS --max-time 3 "$URL/models" > "$TOOLS/models.json" 2>/dev/null; then READY=1; break; fi
  sleep 2
done
[[ $READY == 1 ]] || fail "Server did not start. See $LOG"
jq -e --arg model "$MODEL" '.data | any(.id == $model)' "$TOOLS/models.json" >/dev/null || fail "Model ID not advertised; inspect $TOOLS/models.json"
step 'Testing actual generation (first load may be slow)'
BODY=$(jq -nc --arg model "$MODEL" '{model:$model,messages:[{role:"user",content:"Reply with the single word READY."}],max_tokens:256,temperature:0,reasoning_effort:"off"}')
curl -fsS --max-time 900 "$URL/chat/completions" -H 'Content-Type: application/json' -d "$BODY" > "$TOOLS/smoke.json" || fail "Inference failed. See $LOG"
jq -e '.choices[0].message.content | strings | select(length > 0)' "$TOOLS/smoke.json" || fail 'No generated text; inspect smoke.json and server.log.'
step 'Testing tool-call support'
BODY=$(jq -nc --arg model "$MODEL" '{model:$model,messages:[{role:"user",content:"Call the get_status tool now."}],tools:[{type:"function",function:{name:"get_status",description:"Get status",parameters:{type:"object",properties:{},required:[]}}}],tool_choice:"auto",max_tokens:512,reasoning_effort:"off"}')
if curl -fsS --max-time 300 "$URL/chat/completions" -H 'Content-Type: application/json' -d "$BODY" > "$TOOLS/tool-test.json" && jq -e '.choices[0].message.tool_calls | length > 0' "$TOOLS/tool-test.json" >/dev/null; then
  echo 'Tool-call test passed.'
else
  echo "WARNING: structured tool call not confirmed. Review $TOOLS/tool-test.json and server.log before agentic use."
fi
step 'Installation complete (temporary server stops on exit)'
printf '%s\n' 'Terminal 1: ~/.local/bin/qwen-server' 'Terminal 2: cd /path/to/repo && ~/.local/bin/qwen-code' "MCP tools are configured but disabled; enable selected ones in $TOOLS/opencode.json." "Logs: $LOG" "Metal memory limit raised to ${WIRED_GB} GB via /Library/LaunchDaemons/$LABEL.plist. To revert: sudo launchctl bootout system/$LABEL && sudo rm /Library/LaunchDaemons/$LABEL.plist && sudo sysctl iogpu.wired_limit_mb=0"
