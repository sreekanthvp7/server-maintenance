<#
  run-all.ps1 - set up and update every server from this Windows PC, in one run.

  For each server it:
    1. Adds your SSH key (if you have one), so later runs need no SSH password.
    2. Copies your Ubuntu Pro token to the server for this run only (if pro-token.txt exists).
    3. Installs git and clones the repository on a new server, or runs git pull on an old one.
    4. Runs maintain.sh, which attaches Ubuntu Pro if needed and installs all updates.
    5. Deletes the token copy from the server again.

  Usage (PowerShell, in this folder):
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1 -Check     report only, change nothing
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1            set up / update all servers
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1 -Reboot    same, and reboot if needed
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1 -Server ubuntu@10.0.0.9   one server only

  Other switches:
    -AskProToken   ask for the Ubuntu Pro token now (hidden) instead of reading pro-token.txt
    -NoSshKey      do not add your SSH key to the servers

  Files next to this script (git ignores both, so they are never uploaded):
    hosts.txt      one server per line, like ubuntu@10.0.0.5 (lines starting with # are ignored)
    pro-token.txt  your Ubuntu Pro token on the first line (optional)
#>
param(
    [string[]]$Server,
    [switch]$Check,
    [switch]$Reboot,
    [switch]$AskProToken,
    [switch]$NoSshKey
)

$RepoUrl = 'https://github.com/sreekanthvp7/server-maintenance.git'
$SshOptions = @('-o', 'StrictHostKeyChecking=accept-new')

if ($Check -and $Reboot) {
    Write-Host 'Use -Check or -Reboot, not both.' -ForegroundColor Red
    exit 1
}

# ---------------------------------------------------------------- servers

if ($Server) {
    $servers = $Server
} else {
    $hostsFile = Join-Path $PSScriptRoot 'hosts.txt'
    if (-not (Test-Path $hostsFile)) {
        Write-Host "Missing $hostsFile" -ForegroundColor Red
        Write-Host 'Copy hosts.example.txt to hosts.txt and put your servers in it, one per line,'
        Write-Host 'or name a server with -Server ubuntu@ADDRESS.'
        exit 1
    }
    $servers = Get-Content $hostsFile |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -ne '' -and -not $_.StartsWith('#') }
}
if (-not $servers) {
    Write-Host 'No servers to work on.' -ForegroundColor Red
    exit 1
}

# ---------------------------------------------------------------- Ubuntu Pro token

$token = ''
$tokenFile = Join-Path $PSScriptRoot 'pro-token.txt'
if ($Check) {
    # Check mode never attaches anything.
} elseif ($AskProToken) {
    $secure = Read-Host 'Ubuntu Pro token (typing is hidden; press Enter to skip)' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        $token = ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) + '').Trim()
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
} elseif (Test-Path $tokenFile) {
    $token = ((Get-Content $tokenFile -TotalCount 1) + '').Trim()
}
if ($token -and $token -notmatch '^[A-Za-z0-9_-]+$') {
    Write-Host 'The Ubuntu Pro token has unexpected characters, so it will not be used.' -ForegroundColor Yellow
    $token = ''
}

# ---------------------------------------------------------------- SSH key

$publicKey = ''
if (-not $NoSshKey -and $env:USERPROFILE) {
    foreach ($name in 'id_ed25519.pub', 'id_ecdsa.pub', 'id_rsa.pub') {
        $keyFile = Join-Path $env:USERPROFILE (Join-Path '.ssh' $name)
        if (Test-Path $keyFile) {
            $publicKey = ((Get-Content $keyFile -TotalCount 1) + '').Trim()
            break
        }
    }
    if ($publicKey -match "'") { $publicKey = '' }
}

# Script sent to each server through standard input (never on a command line).
# Lines are joined with LF and there is no final newline: Windows adds CR LF when piping, which
# then lands on the comment line. The server also strips every CR before running it.
$prepLines = @('umask 077')
if ($publicKey) {
    $prepLines += 'mkdir -p "$HOME/.ssh" && touch "$HOME/.ssh/authorized_keys"'
    $prepLines += "key='" + $publicKey + "'"
    $prepLines += 'grep -qxF -- "$key" "$HOME/.ssh/authorized_keys" || printf ''%s\n'' "$key" >> "$HOME/.ssh/authorized_keys"'
}
if ($token) {
    $prepLines += 'printf ''%s\n'' ''' + $token + ''' > "$HOME/.server-maintenance-pro-token"'
}
$prepLines += '# end'
$prepScript = $prepLines -join "`n"

# Command run on each server (kept free of double quotes for Windows PowerShell 5.1).
$options = @()
if ($Check)  { $options += '--check' }
if ($Reboot) { $options += '--reboot' }
$remoteCommand =
    'command -v git >/dev/null || { sudo apt-get update -qq && sudo apt-get install -y -qq git; }; ' +
    'if [ -d ~/server-maintenance/.git ]; then git -C ~/server-maintenance pull --ff-only; ' +
    'else git clone ' + $RepoUrl + ' ~/server-maintenance; fi && ' +
    'sudo ~/server-maintenance/maintain.sh ' + ($options -join ' ') +
    ' --pro-token-file ~/.server-maintenance-pro-token; ' +
    'rc=$?; rm -f ~/.server-maintenance-pro-token; exit $rc'

# ---------------------------------------------------------------- run

if ($publicKey) { Write-Host 'Your SSH key will be added to each server (skip with -NoSshKey).' }
if ($token)     { Write-Host 'Ubuntu Pro will be attached on servers that are not attached yet.' }

$results = @()
foreach ($srv in $servers) {
    Write-Host ''
    Write-Host "==================== $srv ====================" -ForegroundColor Cyan
    $status = 'OK'

    if ($publicKey -or $token) {
        $prepScript | ssh @SshOptions $srv "tr -d '\r' | bash -s"
        if ($LASTEXITCODE -ne 0) { $status = "FAILED to prepare the server (exit code $LASTEXITCODE)" }
    }

    if ($status -eq 'OK') {
        ssh -t @SshOptions $srv $remoteCommand
        if ($LASTEXITCODE -ne 0) { $status = "FAILED (exit code $LASTEXITCODE)" }
    }

    $results += [pscustomobject]@{ Server = $srv; Result = $status }
}

Write-Host ''
Write-Host 'Done:' -ForegroundColor Cyan
$results | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

if ($results | Where-Object { $_.Result -ne 'OK' }) { exit 1 }
