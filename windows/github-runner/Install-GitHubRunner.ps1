<#
.SYNOPSIS
  Installs a self-hosted GitHub Actions runner on this Windows machine as a service.

.DESCRIPTION
  Asks for anything it needs; -Force uses the defaults instead. Every check runs
  before anything changes. Run from an elevated (Administrator) PowerShell:

    powershell -ExecutionPolicy Bypass -File .\Install-GitHubRunner.ps1 [options]

  Exit codes: 2 = missing software, 3 = GitHub permissions, 4 = machine state, 64 = bad input.

.PARAMETER Org
  GitHub organization (default: chomp-automation).
.PARAMETER Repo
  Register to one repository instead of the whole organization.
.PARAMETER Name
  Runner name (default: this computer's name).
.PARAMETER Labels
  Extra comma-separated labels. GitHub adds self-hosted, Windows and X64/ARM64 itself.
.PARAMETER Group
  Organization runner group (default: Default).
.PARAMETER Dir
  Install folder (default: C:\actions-runner\<org> or <org>-<repo>).
.PARAMETER ServiceCredential
  Windows account the service runs as (default: NT AUTHORITY\NETWORK SERVICE).
.PARAMETER RunnerVersion
  Runner release to install, such as 2.338.2 (default: the latest; env RUNNER_VERSION).
  Runner 2.339.0 can't install its Windows service (actions/runner#4929): use 2.338.2.
.PARAMETER Replace
  Replace a runner with the same name, on this machine or on GitHub.
.PARAMETER Force
  Ask nothing: use the defaults and answer yes (including replace). Alias: -f
.PARAMETER Strict
  Fail, instead of warn, when chomp's build tools are missing.
.PARAMETER Check
  Run the checks only. Nothing is changed.
.PARAMETER Uninstall
  Remove the runner from GitHub and this machine.
#>
[CmdletBinding()]
param(
    [string]$Org = $env:RUNNER_ORG,
    [string]$Repo,
    [string]$Name,
    [string]$Labels,
    [string]$Group,
    [string]$Dir,
    [pscredential]$ServiceCredential,
    [string]$RunnerVersion = $env:RUNNER_VERSION,
    [switch]$Replace,
    [Alias('f')][switch]$Force,
    [switch]$Strict,
    [switch]$Check,
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

if ($Repo -and $Group) { Write-Host 'ERROR: -Group only applies to organization runners, not -Repo.'; exit 64 }

# ------------------------------------------------------------------ questions
$Interactive = -not $Force
if ($Interactive -and [Console]::IsInputRedirected) {
    Write-Host "ERROR: There's no console to ask questions in. Run it in a PowerShell window, or pass -Force to use the defaults."
    exit 64
}

# A value already given as a parameter is only validated, not asked again.
function Ask([string]$Current, [string]$Question, [string]$Default, [string]$Pattern, [string]$ErrorText) {
    if ($Current) {
        if ($Current -cmatch $Pattern) { return $Current }
        Write-Host "ERROR: '$Current' is not valid. $ErrorText"; exit 64
    }
    while ($true) {
        if ($script:Interactive) {
            $prompt = if ($Default) { "$Question [$Default]" } else { $Question }
            $answer = Read-Host $prompt
            if (-not $answer) { $answer = $Default }
        } else {
            $answer = $Default
        }
        if ($null -eq $answer) { $answer = '' }
        if ($answer -cmatch $Pattern) { return $answer }
        if (-not $script:Interactive) { Write-Host "ERROR: $ErrorText"; exit 64 }
        Write-Host "  $ErrorText"
    }
}

# Returns $true on yes. -Force always answers yes.
function Confirm-Choice([string]$Question, [bool]$DefaultYes) {
    if (-not $script:Interactive) { return $true }
    $hint = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    $answer = Read-Host "$Question $hint"
    if (-not $answer) { return $DefaultYes }
    return ($answer -match '^(y|yes)$')
}

$NameRe = '^[A-Za-z0-9._-]+$'
$NameErr = 'Use only letters, numbers, dot, dash and underscore.'

$Org = Ask $Org 'GitHub organization' 'chomp-automation' $NameRe $NameErr
if (-not $Repo -and -not $Group -and $Interactive -and -not (Confirm-Choice "Register for every repository in $Org?" $true)) {
    $Repo = Ask '' "Repository in $Org" '' $NameRe $NameErr
}
$OrgOnly = -not $Repo
$Name = Ask $Name 'Runner name' ([Environment]::MachineName) $NameRe $NameErr
if (-not $Uninstall) {
    if (-not $Labels -and $Interactive) {
        $Labels = Ask '' 'Extra labels, comma-separated (Enter for none)' '' '^[A-Za-z0-9._,-]*$' 'Use a comma-separated list of letters, numbers, dot, dash and underscore.'
    }
    if ($Labels -and $Labels -notmatch '^[A-Za-z0-9._,-]+$') { Write-Host 'ERROR: -Labels must be a comma-separated list.'; exit 64 }
    if ($OrgOnly) {
        $Group = Ask $Group 'Runner group' 'Default' '^[A-Za-z0-9._ -]+$' 'Use letters, numbers, spaces, dot, dash and underscore.'
    }
    if (-not $ServiceCredential -and $Interactive -and
        -not (Confirm-Choice 'Run the service as NETWORK SERVICE? Choose n to run it as your account, so jobs see tools installed for you' $true)) {
        $ServiceCredential = Get-Credential -Message 'Windows account for the runner service (for example .\you or DOMAIN\you)'
    }
}

if ($Repo) {
    $Scope = "repos/$Org/$Repo"; $Target = "$Org/$Repo"; $Url = "https://github.com/$Org/$Repo"; $NeedScope = 'repo'
} else {
    $Scope = "orgs/$Org"; $Target = $Org; $Url = "https://github.com/$Org"; $NeedScope = 'admin:org'
}
if (-not $Dir) {
    $root = if ($env:SystemDrive) { $env:SystemDrive } else { 'C:' }
    $Dir = "$root\actions-runner\" + $(if ($Repo) { "$Org-$Repo" } else { $Org })
}

# ------------------------------------------------------------------ reporting
$script:Fails = 0; $script:Warns = 0; $script:ExitCode = 0
function Fail([int]$Code, [string]$What, [string]$Why, [string]$Fix) {
    $script:Fails++
    if ($script:ExitCode -eq 0) { $script:ExitCode = $Code }
    Write-Host "[FAIL] $What" -ForegroundColor Red
    Write-Host "       Why: $Why"
    Write-Host "       Fix: $Fix"
}
function Warn([string]$What, [string]$Why, [string]$Fix) {
    $script:Warns++
    Write-Host "[WARN] $What" -ForegroundColor Yellow
    Write-Host "       Why: $Why"
    Write-Host "       Fix: $Fix"
}
function Ok([string]$What) { Write-Host "[ OK ] $What" -ForegroundColor Green }
function Step([string]$What) { Write-Host "`n==> $What" -ForegroundColor Cyan }
function Die([string]$What) { Write-Host "ERROR: $What" -ForegroundColor Red; exit 1 }
# Missing build tools are warnings unless -Strict.
function Tool-Gap([string]$What, [string]$Why, [string]$Fix) {
    if ($Strict) { Fail 2 $What $Why $Fix } else { Warn $What $Why $Fix }
}

# Runs a native command without PowerShell turning its stderr into errors.
function Invoke-Native([string]$Exe, [string[]]$Arguments, [switch]$Quiet) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        if ($Quiet) { $out = & $Exe @Arguments 2>$null } else { $out = & $Exe @Arguments }
        $script:NativeExit = $LASTEXITCODE
    } finally { $ErrorActionPreference = $old }
    if ($null -eq $out) { return '' }
    return (@($out) -join "`n")
}
# 'gh' is also PowerShell's alias for Get-Help, so always call the GitHub CLI by its path.
$GhExe = Get-Command gh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
function Gh([string[]]$Arguments) { Invoke-Native $GhExe $Arguments -Quiet }
# Parses gh JSON output, or returns $null if the call failed.
function Gh-Json([string[]]$Arguments) {
    $out = Gh $Arguments
    if ($script:NativeExit -ne 0 -or -not $out) { return $null }
    try { return ($out | ConvertFrom-Json) } catch { return $null }
}

function Get-RunnerStatus {
    $data = Gh-Json @('api', "$Scope/actions/runners?per_page=100")
    if (-not $data) { return '' }
    $runner = @($data.runners) | Where-Object { $_.name -eq $Name } | Select-Object -First 1
    if ($runner) { return [string]$runner.status } else { return '' }
}

function Get-TokenScopes {
    $line = (Gh @('api', '-i', 'user')) -split "`r?`n" | Where-Object { $_ -match '^x-oauth-scopes:' } | Select-Object -First 1
    if (-not $line) { return $null }
    return @(($line -replace '^[^:]*:\s*', '') -split ',\s*' | Where-Object { $_ })
}

function Test-GhLogin { [void](Gh @('auth', 'status', '-h', 'github.com')); return ($script:NativeExit -eq 0) }

# Requests a registration-token or remove-token. Returns it, or explains why not.
function Request-Token([string]$Kind) {
    $out = Gh @('api', '-i', '-X', 'POST', "$Scope/actions/runners/$Kind")
    $lines = $out -split "`r?`n"
    $status = ''; $token = ''; $sso = ''
    if ($lines[0] -match '^HTTP/\S+\s+(\d+)') { $status = $Matches[1] }
    if ($out -match '"token":"([^"]+)"') { $token = $Matches[1] }
    $ssoLine = $lines | Where-Object { $_ -match '^x-github-sso:' } | Select-Object -First 1
    if ($ssoLine -and $ssoLine -match 'url=([^\s;]+)') { $sso = $Matches[1] }
    switch ($status) {
        '201' {
            if ($token) { Ok "GitHub issued a $Kind for $Target"; return $token }
            Fail 3 "GitHub's $Kind response had no token" "The runner can't be registered or removed without it." 'Rerun the script. If it repeats, check https://www.githubstatus.com'
        }
        '401' { Fail 3 'GitHub rejected your gh login' 'The saved token is invalid or expired.' "gh auth login -h github.com -s $NeedScope" }
        '403' {
            if ($sso) { Fail 3 "Your token isn't authorized for $Org's single sign-on" "$Org requires SSO approval before tokens can manage it." "Open $sso and authorize the token, then rerun." }
            else { Fail 3 "GitHub refused to issue a $Kind for $Target" "You need admin rights on $Target, and $Org must allow self-hosted runners." "Check $Url/settings/actions/runners, or ask an owner of $Org." }
        }
        '404' { Fail 3 "$Target wasn't found, or your token can't see it" "GitHub hides things you have no access to as 'not found'." "Check the organization and repository names, then run: gh auth refresh -h github.com -s $NeedScope" }
        default {
            $shown = if ($status) { $status } else { 'no response' }
            Fail 3 "Unexpected GitHub response ($shown) asking for a $Kind" "The runner can't be registered or removed without it." 'Rerun the script. If it repeats, check https://www.githubstatus.com'
        }
    }
    return ''
}

# ------------------------------------------------------------------ checks
Write-Host ''
Write-Host 'Checking this machine and GitHub before changing anything.'
Write-Host "Runner '$Name' for $Target in $Dir"
Write-Host ''

# Machine
$OnWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
if (-not $OnWindows) {
    Fail 4 "This isn't Windows" 'This script installs the Windows runner.' 'Use macos/github-runner or linux/github-runner instead.'
}
if ($PSVersionTable.PSVersion -lt [version]'5.1') {
    Fail 2 "PowerShell $($PSVersionTable.PSVersion) is too old" 'The script needs Windows PowerShell 5.1 or newer.' 'Install Windows Management Framework 5.1, or run it in PowerShell 7.'
}
$cpu = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
switch ($cpu) {
    'AMD64' { $RunnerArch = 'x64'; $ArchLabel = 'X64' }
    'ARM64' { $RunnerArch = 'arm64'; $ArchLabel = 'ARM64' }
    default { $RunnerArch = ''; $ArchLabel = ''; Fail 4 "Unsupported CPU: $cpu" 'GitHub only ships Windows runners for x64 and ARM64.' 'Use an x64 or ARM64 machine.' }
}
if ($OnWindows) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Fail 4 'PowerShell is not running as Administrator' 'Installing or removing the runner service needs admin rights.' 'Right-click Start, choose Terminal (Admin), and rerun.'
    }
}
$configured = Test-Path ([IO.Path]::Combine($Dir, '.runner'))
if ($configured) {
    if ($Uninstall) { Ok "Found the runner configured in $Dir" }
    elseif ($Replace -or (Confirm-Choice "A runner is already configured in $Dir. Replace it?" $false)) {
        $Replace = $true; Ok "The runner already in $Dir will be replaced"
    } else {
        Fail 4 "A runner is already configured in $Dir" 'Installing over it would leave the old registration behind.' 'Rerun and choose to replace it, or remove it first with -Uninstall.'
    }
} elseif ($Uninstall) {
    Fail 4 "No runner is configured in $Dir" 'There is nothing on this machine to uninstall.' 'Pass the folder it was installed in with -Dir.'
}
if (-not $Uninstall -and $OnWindows) {
    $drive = Get-PSDrive -Name ((Split-Path -Qualifier $Dir).TrimEnd(':')) -ErrorAction SilentlyContinue
    if (-not $drive) {
        Fail 4 "The drive for $Dir doesn't exist" 'The runner needs a folder to install into.' 'Choose another location with -Dir.'
    } elseif ($drive.Free -lt 5GB) {
        Fail 4 "Less than 5 GB free on the drive holding $Dir" "The runner and the jobs' working files need room." 'Free up disk space, or choose another location with -Dir.'
    } else {
        Ok ('Disk space: {0:N0} GB free' -f ($drive.Free / 1GB))
    }
}

# Software
$HaveGh = [bool]$GhExe
if ($HaveGh) { Ok 'Tools: gh' }
else { Fail 2 'GitHub CLI (gh) is not installed' 'It is used to get the registration token and check your permissions.' 'winget install --id GitHub.cli, then open a new PowerShell window' }

$Online = $true
foreach ($site in 'https://github.com', 'https://api.github.com') {
    try { [void](Invoke-WebRequest -Uri $site -Method Head -UseBasicParsing -TimeoutSec 10) }
    catch {
        $Online = $false
        Fail 4 "Can't reach $site" 'The runner downloads from and talks to GitHub.' 'Check the network, VPN or proxy, then rerun.'
    }
}
if ($Online) { Ok 'Network: GitHub is reachable' }

# GitHub permissions
$RegToken = ''; $RemoveToken = ''
if ($HaveGh -and $Online) {
    $before = $script:Fails
    if (-not (Test-GhLogin) -and $Interactive -and (Confirm-Choice 'gh is not logged in to github.com. Log in now?' $true)) {
        & $GhExe auth login -h github.com -s $NeedScope
    }
    if (-not (Test-GhLogin)) {
        Fail 3 'gh is not logged in to github.com' 'Its login is used to register the runner.' "gh auth login -h github.com -s $NeedScope"
    } else {
        Ok 'gh is logged in'
        $scopes = Get-TokenScopes
        if ($scopes -and ($scopes -notcontains $NeedScope) -and $Interactive -and
            (Confirm-Choice "Your gh token is missing the $NeedScope scope. Add it now (opens a browser)?" $true)) {
            & $GhExe auth refresh -h github.com -s $NeedScope
            $scopes = Get-TokenScopes
        }
        if (-not $scopes) { Ok 'Token scopes: not listed (fine-grained token). The token request below is the real test.' }
        elseif ($scopes -contains $NeedScope) { Ok "Token has the $NeedScope scope" }
        else { Fail 3 "Your gh token is missing the $NeedScope scope" "GitHub requires it to add or remove runners for $Target." "gh auth refresh -h github.com -s $NeedScope" }

        if ($Repo) {
            $repoInfo = Gh-Json @('api', "repos/$Org/$Repo")
            if (-not $repoInfo) { Fail 3 "$Target wasn't found, or your token can't see it" 'GitHub hides repositories you have no access to.' 'Check the organization and repository names.' }
            elseif ($repoInfo.permissions.admin) { Ok "You are an admin of $Target" }
            else { Fail 3 "You are not an admin of $Target" 'Only repository admins can add runners to it.' "Ask an admin of $Target for the Admin role." }
        } else {
            $membership = Gh-Json @('api', "user/memberships/orgs/$Org")
            if (-not $membership) { Fail 3 "You are not a member of $Org, or it doesn't exist" "Only owners of $Org can add organization runners." 'Check the organization name, or ask an owner to add you.' }
            elseif ($membership.role -eq 'admin') { Ok "You are an owner of $Org" }
            else { Fail 3 "Your role in $Org is '$($membership.role)', not owner" "Only owners of $Org can add organization runners." 'Ask an owner to make you an owner, or register for a repository you admin.' }
        }
    }

    # Only ask for tokens once everything above passed, so each problem is explained once.
    if ($script:Fails -eq $before) {
        if ($Uninstall) {
            $RemoveToken = Request-Token 'remove-token'
        } else {
            if ($configured -and $Replace) { $RemoveToken = Request-Token 'remove-token' }
            $RegToken = Request-Token 'registration-token'

            if (-not $configured) {
                $existing = Get-RunnerStatus
                if ($existing) {
                    if ($Replace -or (Confirm-Choice "A runner named '$Name' is already registered on $Target ($existing). Replace it?" $false)) {
                        $Replace = $true; Ok "Runner '$Name' on GitHub ($existing) will be replaced"
                    } else {
                        Fail 4 "A runner named '$Name' is already registered on $Target ($existing)" "Two runners can't share a name." 'Rerun and choose to replace it, or pick another name.'
                    }
                }
            }

            if ($OrgOnly) {
                $groups = Gh-Json @('api', "orgs/$Org/actions/runner-groups?per_page=100")
                $match = if ($groups) { @($groups.runner_groups) | Where-Object { $_.name -eq $Group } | Select-Object -First 1 } else { $null }
                if (-not $match) {
                    Fail 3 "Runner group '$Group' doesn't exist in $Org" 'The runner has to join an existing group.' "Create it at $Url/settings/actions/runner-groups, or use Default."
                } elseif ($match.allows_public_repositories -and @(Gh-Json @('api', "orgs/$Org/repos?type=public&per_page=1")).Count -gt 0) {
                    Warn "Runner group '$Group' allows public repositories, and $Org has some" 'A pull request from a fork could run code on this machine.' "Turn off 'Allow public repositories' for the group at $Url/settings/actions/runner-groups"
                } else {
                    Ok "Runner group '$Group' is limited to private repositories"
                }
            }
        }
    }
}

# Build tools chomp's Windows release job expects (Node and Rust are installed by the job).
if (-not $Uninstall -and $OnWindows) {
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        Tool-Gap 'git is not installed' 'Jobs check out code with it.' 'winget install --id Git.Git --scope machine'
    }
    $pyOk = $false
    foreach ($py in 'python', 'py') {
        if (Get-Command $py -CommandType Application -ErrorAction SilentlyContinue) {
            $v = Invoke-Native $py @('-c', 'import sys; print(sys.version_info >= (3, 13))') -Quiet
            if ($v -match 'True') { $pyOk = $true; break }
        }
    }
    if (-not $pyOk) {
        Tool-Gap 'Python 3.13 or newer is not installed' "chomp's Windows release job needs it on PATH." 'winget install --id Python.Python.3.13 --scope machine'
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vc = if (Test-Path $vswhere) { Invoke-Native $vswhere @('-products', '*', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath') -Quiet } else { '' }
    if (-not $vc) {
        Tool-Gap 'Visual Studio C++ build tools are not installed' "chomp's Windows release job compiles Rust code with them." 'winget install Microsoft.VisualStudio.2022.BuildTools --override "--wait --passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"'
    }
}

Write-Host ''
if ($script:Fails -gt 0) {
    Write-Host "$($script:Fails) check(s) failed. Nothing was changed."
    exit $script:ExitCode
}
if ($Check) {
    Write-Host "All checks passed ($($script:Warns) warning(s)). Nothing was changed (-Check)."
    exit 0
}

# ------------------------------------------------------------------ changes
$account = if ($ServiceCredential) { $ServiceCredential.UserName } else { 'NT AUTHORITY\NETWORK SERVICE' }
if ($Uninstall) {
    Write-Host "About to remove runner '$Name' from $Target and delete $Dir."
} else {
    Write-Host "About to install runner '$Name' for $Target in $Dir."
    $shownLabels = "self-hosted, Windows, $ArchLabel"; if ($Labels) { $shownLabels += ", $Labels" }
    $groupText = if ($Group) { ". Group: $Group" } else { '' }
    Write-Host "Labels: $shownLabels$groupText"
    Write-Host "Service account: $account"
    if ($Replace) { Write-Host 'The existing runner with this name will be replaced.' }
}
if (-not (Confirm-Choice 'Continue?' $true)) { Write-Host 'Stopped. Nothing was changed.'; exit 0 }

# Unregisters from GitHub (which also removes the service) and deletes the install folder.
function Remove-LocalRunner {
    Step "Removing the runner in $Dir"
    Push-Location $Dir
    try {
        [void](Invoke-Native ([IO.Path]::Combine($Dir, 'config.cmd')) @('remove', '--token', $RemoveToken))
        if ($script:NativeExit -ne 0) { Write-Host "WARNING: GitHub didn't confirm removal. It may already be gone there." }
    } finally { Pop-Location }
    Remove-Item -Recurse -Force $Dir
}

if ($Uninstall) {
    Remove-LocalRunner
    Write-Host "`nDone. Runner '$Name' was removed from $Target and this machine."
    exit 0
}

if ($RunnerVersion) {
    Step "Downloading runner $RunnerVersion"
    $release = Gh-Json @('api', "repos/actions/runner/releases/tags/v$($RunnerVersion.TrimStart('v'))")
    if (-not $release) { Die "Couldn't find runner release v$RunnerVersion." }
} else {
    Step 'Downloading the latest runner'
    $release = Gh-Json @('api', 'repos/actions/runner/releases/latest')
    if (-not $release) { Die "Couldn't look up the latest runner release." }
}
$version = $release.tag_name.TrimStart('v')
$key = "win-$RunnerArch"
$pkg = "actions-runner-$key-$version.zip"
if ($release.body -notmatch "<!-- BEGIN SHA $key -->([0-9a-f]{64})<!-- END SHA $key -->") { Die "Couldn't find the published checksum for $pkg." }
$sha = $Matches[1]
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $zip = Join-Path $tmp $pkg
    Invoke-WebRequest -Uri "https://github.com/actions/runner/releases/download/v$version/$pkg" -OutFile $zip -UseBasicParsing
    if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne $sha) { Die "Checksum mismatch for $pkg. The download was not used." }
    Write-Host "Runner $version downloaded and verified."

    if (Test-Path ([IO.Path]::Combine($Dir, '.runner'))) { Remove-LocalRunner }

    Step "Configuring runner '$Name' for $Target"
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    Expand-Archive -Path $zip -DestinationPath $Dir -Force
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

$cfg = @('--unattended', '--url', $Url, '--token', $RegToken, '--name', $Name, '--work', '_work', '--runasservice')
if ($Labels) { $cfg += @('--labels', $Labels) }
if ($Group) { $cfg += @('--runnergroup', $Group) }
if ($Replace) { $cfg += '--replace' }
if ($ServiceCredential) {
    $cfg += @('--windowslogonaccount', $ServiceCredential.UserName, '--windowslogonpassword', $ServiceCredential.GetNetworkCredential().Password)
}
Push-Location $Dir
try {
    [void](Invoke-Native ([IO.Path]::Combine($Dir, 'config.cmd')) $cfg)
    if ($script:NativeExit -ne 0) { Die "The runner's configuration failed. See the messages above and $Dir\_diag." }
} finally { Pop-Location }

Step 'Waiting for GitHub to show the runner online'
for ($i = 0; $i -lt 24; $i++) {
    if ((Get-RunnerStatus) -eq 'online') {
        Write-Host "`nDone. Runner '$Name' is online for $Target."
        Write-Host 'It runs as a Windows service and starts automatically at boot.'
        exit 0
    }
    Start-Sleep -Seconds 5
}
Die "The runner was installed but isn't online after 2 minutes. Check $Dir\_diag and $Url/settings/actions/runners"
