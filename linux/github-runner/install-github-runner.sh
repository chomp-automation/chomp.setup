#!/bin/bash
# Installs a self-hosted GitHub Actions runner on this Linux machine as a systemd service.
# Asks for anything it needs; --force uses the defaults instead. Every check runs
# before anything changes. Review before running.
set -euo pipefail
export PATH="/usr/local/bin:$PATH"

ORG=${RUNNER_ORG:-} REPO="" NAME="" LABELS="" GROUP="" DIR=""
ORG_ONLY=0 REPLACE=0 STRICT=0 CHECK_ONLY=0 UNINSTALL=0 FORCE=0
REG_TOKEN="" REMOVE_TOKEN=""

usage() {
  cat <<'EOF'
Usage: install-github-runner.sh [options]

Asks a question for every value you don't pass as an option.

  --org NAME      GitHub organization (default: chomp-automation)
  --repo NAME     Register to one repository instead of the whole organization
  --name NAME     Runner name (default: this machine's short hostname)
  --labels a,b    Extra labels. GitHub adds self-hosted, Linux and X64/ARM64/ARM itself.
  --group NAME    Organization runner group (default: Default)
  --dir PATH      Install folder (default: ~/actions-runner/<org> or <org>-<repo>)
  --replace       Replace a runner with the same name, on this machine or on GitHub
  -f, --force     Ask nothing: use the defaults and answer yes (including replace)
  --strict        Fail, instead of warn, when chomp's build tools are missing
  --check         Run the checks only. Nothing is changed.
  --uninstall     Remove the runner from GitHub and this machine
  -h, --help      Show this help
EOF
}

need_value() { [[ $# -ge 2 && -n $2 && $2 != -* ]] || { echo "ERROR: $1 needs a value." >&2; exit 64; }; }
while [[ $# -gt 0 ]]; do
  case $1 in
    --org)       need_value "$@"; ORG=$2; shift 2 ;;
    --repo)      need_value "$@"; REPO=$2; shift 2 ;;
    --name)      need_value "$@"; NAME=$2; shift 2 ;;
    --labels)    need_value "$@"; LABELS=$2; shift 2 ;;
    --group)     need_value "$@"; GROUP=$2; shift 2 ;;
    --dir)       need_value "$@"; DIR=$2; shift 2 ;;
    --replace)   REPLACE=1; shift ;;
    -f|--force)  FORCE=1; shift ;;
    --strict)    STRICT=1; shift ;;
    --check)     CHECK_ONLY=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *) echo "ERROR: Unknown option: $1" >&2; usage >&2; exit 64 ;;
  esac
done
[[ -z $REPO || -z $GROUP ]] || { echo "ERROR: --group only applies to organization runners, not --repo." >&2; exit 64; }

# ------------------------------------------------------------------ questions
INTERACTIVE=1
if (( FORCE )); then
  INTERACTIVE=0
elif ! { : </dev/tty; } 2>/dev/null; then
  echo "ERROR: There's no terminal to ask questions in. Run it from Terminal, or pass --force to use the defaults." >&2
  exit 64
fi

# ask VAR "Question" default regex "error message"
# A value already given as an option is only validated, not asked again.
ask() {
  local var=$1 question=$2 default=$3 pattern=$4 error=$5 answer current=${!1-}
  if [[ -n $current ]]; then
    [[ $current =~ $pattern ]] && return
    echo "ERROR: '$current' is not valid. $error" >&2; exit 64
  fi
  while :; do
    if (( INTERACTIVE )); then
      read -r -p "$question${default:+ [$default]}: " answer </dev/tty || answer=""
      answer=${answer:-$default}
    else
      answer=$default
    fi
    if [[ $answer =~ $pattern ]]; then printf -v "$var" '%s' "$answer"; return; fi
    (( INTERACTIVE )) || { echo "ERROR: $error" >&2; exit 64; }
    echo "  $error"
  done
}

# confirm "Question" y|n   Succeeds on yes. --force always answers yes.
confirm() {
  local answer
  (( INTERACTIVE )) || return 0
  read -r -p "$1 $([[ $2 == y ]] && echo '[Y/n]' || echo '[y/N]'): " answer </dev/tty || answer=""
  answer=$(printf '%s' "${answer:-$2}" | tr '[:upper:]' '[:lower:]')
  [[ $answer == y || $answer == yes ]]
}

NAME_RE='^[A-Za-z0-9._-]+$'
NAME_ERR='Use only letters, numbers, dot, dash and underscore.'

ask ORG "GitHub organization" chomp-automation "$NAME_RE" "$NAME_ERR"
if [[ -z $REPO && -z $GROUP ]] && (( INTERACTIVE )) && ! confirm "Register for every repository in $ORG?" y; then
  ask REPO "Repository in $ORG" "" "$NAME_RE" "$NAME_ERR"
fi
[[ -n $REPO ]] || ORG_ONLY=1
ask NAME "Runner name" "$(hostname -s)" "$NAME_RE" "$NAME_ERR"
if (( ! UNINSTALL )); then
  if [[ -z $LABELS ]] && (( INTERACTIVE )); then
    ask LABELS "Extra labels, comma-separated (Enter for none)" "" '^[A-Za-z0-9._,-]*$' 'Use a comma-separated list of letters, numbers, dot, dash and underscore.'
  fi
  [[ $LABELS =~ ^[A-Za-z0-9._,-]*$ ]] || { echo "ERROR: --labels must be a comma-separated list." >&2; exit 64; }
  if (( ORG_ONLY )); then
    ask GROUP "Runner group" Default '^[A-Za-z0-9._ -]+$' 'Use letters, numbers, spaces, dot, dash and underscore.'
  fi
fi

if [[ -n $REPO ]]; then
  SCOPE="repos/$ORG/$REPO"; TARGET="$ORG/$REPO"; URL="https://github.com/$ORG/$REPO"; NEED_SCOPE=repo
else
  SCOPE="orgs/$ORG"; TARGET="$ORG"; URL="https://github.com/$ORG"; NEED_SCOPE=admin:org
fi
DIR=${DIR:-"$HOME/actions-runner/$ORG${REPO:+-$REPO}"}

# ------------------------------------------------------------------ reporting
FAILS=0 WARNS=0 EXIT_CODE=0
# Exit codes: 2 = missing software, 3 = GitHub permissions, 4 = machine state, 64 = bad input.
fail() { FAILS=$((FAILS + 1)); [[ $EXIT_CODE != 0 ]] || EXIT_CODE=$1
  printf '[FAIL] %s\n       Why: %s\n       Fix: %s\n' "$2" "$3" "$4"; }
warn() { WARNS=$((WARNS + 1)); printf '[WARN] %s\n       Why: %s\n       Fix: %s\n' "$1" "$2" "$3"; }
ok()   { printf '[ OK ] %s\n' "$1"; }
step() { printf '\n==> %s\n' "$1"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

# Status GitHub shows for a runner with this name, if one is registered.
runner_status() { gh api --paginate "$SCOPE/actions/runners?per_page=100" \
  -q ".runners[] | select(.name == \"$NAME\") | .status" 2>/dev/null || true; }

# Requests a registration-token or remove-token. Sets TOKEN, or explains why not.
TOKEN=""
request_token() {
  local kind=$1 out status sso
  out=$(gh api -i -X POST "$SCOPE/actions/runners/$kind" 2>/dev/null | tr -d '\r' || true)
  status=$(printf '%s\n' "$out" | awk 'NR == 1 { print $2 }')
  TOKEN=$(printf '%s\n' "$out" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p' | head -1)
  sso=$(printf '%s\n' "$out" | awk 'tolower($0) ~ /^x-github-sso:/' | sed -n 's/.*url=\([^ ;]*\).*/\1/p')
  case $status in
    201) if [[ -n $TOKEN ]]; then ok "GitHub issued a $kind for $TARGET"; return 0; fi
         fail 3 "GitHub's $kind response had no token" "The runner can't be registered or removed without it." "Rerun the script. If it repeats, check https://www.githubstatus.com" ;;
    401) fail 3 "GitHub rejected your gh login" "The saved token is invalid or expired." "gh auth login -h github.com -s $NEED_SCOPE" ;;
    403) if [[ -n $sso ]]; then
           fail 3 "Your token isn't authorized for $ORG's single sign-on" "$ORG requires SSO approval before tokens can manage it." "Open $sso and authorize the token, then rerun."
         else
           fail 3 "GitHub refused to issue a $kind for $TARGET" "You need admin rights on $TARGET, and $ORG must allow self-hosted runners." "Check $URL/settings/actions/runners, or ask an owner of $ORG."
         fi ;;
    404) fail 3 "$TARGET wasn't found, or your token can't see it" "GitHub hides things you have no access to as 'not found'." "Check the organization and repository names, then run: gh auth refresh -h github.com -s $NEED_SCOPE" ;;
    *)   fail 3 "Unexpected GitHub response (${status:-no response}) asking for a $kind" "The runner can't be registered or removed without it." "Rerun the script. If it repeats, check https://www.githubstatus.com" ;;
  esac
  TOKEN=""; return 1
}

# Missing build tools are warnings unless --strict.
tool_gap() { if (( STRICT )); then fail 2 "$1" "$2" "$3"; else warn "$1" "$2" "$3"; fi; }

# ------------------------------------------------------------------ checks
echo
echo "Checking this machine and GitHub before changing anything."
echo "Runner '$NAME' for $TARGET in $DIR"
echo

# Machine
if [[ $(uname -s) != Linux ]]; then
  fail 4 "This isn't Linux" "This script installs the Linux runner." "Use macos/github-runner or windows/github-runner instead."
fi
case $(uname -m) in
  x86_64)        RUNNER_ARCH=x64;   ARCH_LABEL=X64 ;;
  aarch64|arm64) RUNNER_ARCH=arm64; ARCH_LABEL=ARM64 ;;
  armv7l)        RUNNER_ARCH=arm;   ARCH_LABEL=ARM ;;
  *)             RUNNER_ARCH="";    ARCH_LABEL=""; fail 4 "Unsupported CPU: $(uname -m)" "GitHub only ships Linux runners for x64, ARM64 and ARM." "Use an x64 or ARM machine." ;;
esac
if [[ $EUID == 0 ]]; then
  fail 4 "Running as root (sudo)" "The runner refuses to run as root. The service runs as your user, and the script uses sudo only where it must." "Rerun as your normal user, without sudo."
fi
if [[ ! -d /run/systemd/system ]]; then
  fail 4 "systemd is not running" "The runner is installed as a systemd service so it starts at boot." "Use a systemd-based distribution. On WSL, set systemd=true in /etc/wsl.conf and restart WSL."
fi
if ! command -v sudo >/dev/null 2>&1; then
  fail 4 "sudo is not installed" "Installing the systemd service needs root." "Install sudo and add your user to it, or ask an administrator."
elif (( INTERACTIVE )) && [[ $EUID != 0 ]]; then
  echo "sudo is needed to install the service. You may be asked for your password."
  sudo -v </dev/tty || fail 4 "sudo didn't work for $USER" "Installing the systemd service needs root." "Ask an administrator to give $USER sudo rights."
elif [[ $EUID != 0 ]] && ! sudo -n true 2>/dev/null; then
  fail 4 "sudo needs a password, and --force can't ask for one" "Installing the systemd service needs root." "Run 'sudo -v' first so sudo remembers you, then rerun with --force."
fi
if ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q libicu; then
  fail 2 "ICU (libicu) is not installed" "The runner is a .NET app and won't start without it." "Debian/Ubuntu: sudo apt-get install -y libicu-dev   Fedora/RHEL: sudo dnf install -y libicu"
fi
if [[ -f $DIR/.runner ]]; then
  if (( UNINSTALL )); then
    ok "Found the runner configured in $DIR"
  elif (( REPLACE )) || confirm "A runner is already configured in $DIR. Replace it?" n; then
    REPLACE=1; ok "The runner already in $DIR will be replaced"
  else
    fail 4 "A runner is already configured in $DIR" "Installing over it would leave the old registration behind." "Rerun and choose to replace it, or remove it first with --uninstall."
  fi
elif (( UNINSTALL )); then
  fail 4 "No runner is configured in $DIR" "There is nothing on this machine to uninstall." "Pass the folder it was installed in with --dir."
fi
if (( ! UNINSTALL )); then
  parent=$DIR; while [[ ! -d $parent ]]; do parent=$(dirname "$parent"); done
  free_kb=$(df -Pk "$parent" | awk 'NR == 2 { print $4 }')
  if (( free_kb < 5 * 1024 * 1024 )); then
    fail 4 "Less than 5 GB free on the disk holding $DIR" "The runner and the jobs' working files need room." "Free up disk space, or choose another location with --dir."
  else
    ok "Disk space: $((free_kb / 1024 / 1024)) GB free"
  fi
fi

# Software
HAVE_GH=1
for tool in curl tar sha256sum gh; do
  command -v "$tool" >/dev/null 2>&1 && continue
  case $tool in
    gh) HAVE_GH=0; fail 2 "GitHub CLI (gh) is not installed" "It is used to get the registration token and check your permissions." "See https://github.com/cli/cli/blob/trunk/docs/install_linux.md" ;;
    *)  fail 2 "$tool is not installed" "It is used to download and verify the runner." "Install it with your package manager, for example: sudo apt-get install -y $tool" ;;
  esac
done
(( HAVE_GH == 0 )) || ok "Tools: curl, tar, sha256sum, gh"

ONLINE=1
for host in https://github.com https://api.github.com; do
  if ! curl -fsS -o /dev/null --max-time 10 "$host" 2>/dev/null; then
    ONLINE=0; fail 4 "Can't reach $host" "The runner downloads from and talks to GitHub." "Check the network, VPN or proxy, then rerun."
  fi
done
(( ONLINE == 0 )) || ok "Network: GitHub is reachable"

token_scopes() { gh api -i user 2>/dev/null | tr -d '\r' | awk 'tolower($0) ~ /^x-oauth-scopes:/ { sub(/^[^:]*: */, ""); print }'; }

# GitHub permissions
if (( HAVE_GH && ONLINE )); then
  before=$FAILS
  if ! gh auth status -h github.com >/dev/null 2>&1 && (( INTERACTIVE )) && confirm "gh is not logged in to github.com. Log in now?" y; then
    gh auth login -h github.com -s "$NEED_SCOPE" </dev/tty || true
  fi
  if ! gh auth status -h github.com >/dev/null 2>&1; then
    fail 3 "gh is not logged in to github.com" "Its login is used to register the runner." "gh auth login -h github.com -s $NEED_SCOPE"
  else
    ok "gh is logged in"
    scopes=$(token_scopes)
    if [[ -n $scopes && ", $scopes," != *", $NEED_SCOPE,"* ]] && (( INTERACTIVE )) \
       && confirm "Your gh token is missing the $NEED_SCOPE scope. Add it now (opens a browser)?" y; then
      gh auth refresh -h github.com -s "$NEED_SCOPE" </dev/tty || true
      scopes=$(token_scopes)
    fi
    if [[ -z $scopes ]]; then
      ok "Token scopes: not listed (fine-grained token). The token request below is the real test."
    elif [[ ", $scopes," == *", $NEED_SCOPE,"* ]]; then
      ok "Token has the $NEED_SCOPE scope"
    else
      fail 3 "Your gh token is missing the $NEED_SCOPE scope" "GitHub requires it to add or remove runners for $TARGET." "gh auth refresh -h github.com -s $NEED_SCOPE"
    fi
    if [[ -n $REPO ]]; then
      admin=$(gh api "repos/$ORG/$REPO" -q .permissions.admin 2>/dev/null) || admin=""
      case $admin in
        true)  ok "You are an admin of $TARGET" ;;
        false) fail 3 "You are not an admin of $TARGET" "Only repository admins can add runners to it." "Ask an admin of $TARGET for the Admin role." ;;
        *)     fail 3 "$TARGET wasn't found, or your token can't see it" "GitHub hides repositories you have no access to." "Check the organization and repository names." ;;
      esac
    else
      role=$(gh api "user/memberships/orgs/$ORG" -q .role 2>/dev/null) || role=""
      case $role in
        admin) ok "You are an owner of $ORG" ;;
        "")    fail 3 "You are not a member of $ORG, or it doesn't exist" "Only owners of $ORG can add organization runners." "Check the organization name, or ask an owner to add you." ;;
        *)     fail 3 "Your role in $ORG is '$role', not owner" "Only owners of $ORG can add organization runners." "Ask an owner to make you an owner, or register for a repository you admin." ;;
      esac
    fi
  fi

  # Only ask for tokens once everything above passed, so each problem is explained once.
  if (( FAILS == before )); then
    if (( UNINSTALL )); then
      request_token remove-token && REMOVE_TOKEN=$TOKEN
    else
      if [[ -f $DIR/.runner ]] && (( REPLACE )); then request_token remove-token && REMOVE_TOKEN=$TOKEN; fi
      request_token registration-token && REG_TOKEN=$TOKEN

      if [[ ! -f $DIR/.runner ]]; then
        existing=$(runner_status)
        if [[ -z $existing ]]; then
          :
        elif (( REPLACE )) || confirm "A runner named '$NAME' is already registered on $TARGET ($existing). Replace it?" n; then
          REPLACE=1; ok "Runner '$NAME' on GitHub ($existing) will be replaced"
        else
          fail 4 "A runner named '$NAME' is already registered on $TARGET ($existing)" "Two runners can't share a name." "Rerun and choose to replace it, or pick another name."
        fi
      fi

      if (( ORG_ONLY )); then
        public=$(gh api "orgs/$ORG/actions/runner-groups?per_page=100" \
          -q ".runner_groups[] | select(.name == \"$GROUP\") | .allows_public_repositories" 2>/dev/null) || public=""
        if [[ -z $public ]]; then
          fail 3 "Runner group '$GROUP' doesn't exist in $ORG" "The runner has to join an existing group." "Create it at $URL/settings/actions/runner-groups, or use Default."
        elif [[ $public == true ]] && [[ -n $(gh api "orgs/$ORG/repos?type=public&per_page=1" -q '.[].name' 2>/dev/null) ]]; then
          warn "Runner group '$GROUP' allows public repositories, and $ORG has some" "A pull request from a fork could run code on this machine." "Turn off 'Allow public repositories' for the group at $URL/settings/actions/runner-groups"
        else
          ok "Runner group '$GROUP' is limited to private repositories"
        fi
      fi
    fi
  fi
fi

# Build tools chomp's Linux release job expects (Python, Node and Rust are installed by the job).
if (( ! UNINSTALL )); then
  command -v git >/dev/null 2>&1 || tool_gap "git is not installed" "Jobs check out code with it." "sudo apt-get install -y git"
  if command -v dpkg-query >/dev/null 2>&1; then
    missing=""
    for pkg in libwebkit2gtk-4.1-dev libayatana-appindicator3-dev libxdo-dev libssl-dev librsvg2-dev patchelf libdbus-1-dev; do
      dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed' || missing="$missing $pkg"
    done
    [[ -z $missing ]] || tool_gap "Missing packages for chomp's Linux build:$missing" "chomp's Linux release job builds the desktop app with them." "sudo apt-get install -y$missing"
  fi
fi
echo
if (( FAILS > 0 )); then
  echo "$FAILS check(s) failed. Nothing was changed."
  exit "$EXIT_CODE"
fi
if (( CHECK_ONLY )); then
  echo "All checks passed ($WARNS warning(s)). Nothing was changed (--check)."
  exit 0
fi

# ------------------------------------------------------------------ changes
if (( UNINSTALL )); then
  echo "About to remove runner '$NAME' from $TARGET and delete $DIR."
else
  echo "About to install runner '$NAME' for $TARGET in $DIR."
  echo "Labels: self-hosted, Linux, $ARCH_LABEL${LABELS:+, $LABELS}${GROUP:+. Group: $GROUP}"
  (( ! REPLACE )) || echo "The existing runner with this name will be replaced."
fi
confirm "Continue?" y || { echo "Stopped. Nothing was changed."; exit 0; }

# Stops the service, unregisters from GitHub and deletes the install folder.
remove_local() {
  step "Removing the runner in $DIR"
  ( cd "$DIR"
    if [[ -f .service ]]; then sudo ./svc.sh stop || true; sudo ./svc.sh uninstall || true; fi
    ./config.sh remove --token "$REMOVE_TOKEN" || echo "WARNING: GitHub didn't confirm removal. It may already be gone there." )
  rm -rf "$DIR"
}

if (( UNINSTALL )); then
  remove_local
  echo; echo "Done. Runner '$NAME' was removed from $TARGET and this machine."
  exit 0
fi

step "Downloading the latest runner"
VERSION=$(gh api repos/actions/runner/releases/latest -q .tag_name) || die "Couldn't look up the latest runner release."
VERSION=${VERSION#v}
KEY="linux-$RUNNER_ARCH"
PKG="actions-runner-$KEY-$VERSION.tar.gz"
SHA=$(gh api repos/actions/runner/releases/latest -q .body \
  | sed -n "s/.*<!-- BEGIN SHA $KEY -->\([0-9a-f]\{64\}\)<!-- END SHA $KEY -->.*/\1/p" | head -1)
[[ -n $SHA ]] || die "Couldn't find the published checksum for $PKG."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
curl -fsSL "https://github.com/actions/runner/releases/download/v$VERSION/$PKG" -o "$TMP/$PKG"
echo "$SHA  $TMP/$PKG" | sha256sum -c - >/dev/null || die "Checksum mismatch for $PKG. The download was not used."
echo "Runner $VERSION downloaded and verified."

if [[ -f $DIR/.runner ]]; then remove_local; fi

step "Configuring runner '$NAME' for $TARGET"
mkdir -p "$DIR"
tar -xzf "$TMP/$PKG" -C "$DIR"
args=(--unattended --url "$URL" --token "$REG_TOKEN" --name "$NAME" --work _work)
[[ -z $LABELS ]] || args+=(--labels "$LABELS")
[[ -z $GROUP  ]] || args+=(--runnergroup "$GROUP")
(( ! REPLACE )) || args+=(--replace)
( cd "$DIR" && ./config.sh "${args[@]}" )

step "Starting the runner service"
( cd "$DIR" && sudo ./svc.sh install "$USER" && sudo ./svc.sh start )

step "Waiting for GitHub to show the runner online"
for _ in $(seq 1 24); do
  if [[ $(runner_status) == online ]]; then
    echo; echo "Done. Runner '$NAME' is online for $TARGET."
    echo "It starts automatically when this machine boots."
    exit 0
  fi
  sleep 5
done
die "The runner was installed but isn't online after 2 minutes. Check $DIR/_diag and $URL/settings/actions/runners"
