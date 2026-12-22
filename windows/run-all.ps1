<#
  run-all.ps1 - run "git pull" and maintain.sh on every server listed in hosts.txt.

  Usage (PowerShell, in this folder):
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1 -Check    report only, change nothing
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1           apply updates
    powershell -ExecutionPolicy Bypass -File .\run-all.ps1 -Reboot   apply, reboot if needed

  hosts.txt: one server per line, like ubuntu@10.0.0.5. Lines starting with # are ignored.
#>
param(
    [switch]$Check,
    [switch]$Reboot
)

$hostsFile = Join-Path $PSScriptRoot 'hosts.txt'
if (-not (Test-Path $hostsFile)) {
    Write-Host "Missing $hostsFile" -ForegroundColor Red
    Write-Host "Copy hosts.example.txt to hosts.txt and put your servers in it, one per line."
    exit 1
}

if ($Check -and $Reboot) {
    Write-Host "Use -Check or -Reboot, not both." -ForegroundColor Red
    exit 1
}

$options = @()
if ($Check)  { $options += '--check' }
if ($Reboot) { $options += '--reboot' }
$remoteCommand = "cd ~/server-maintenance && git pull --ff-only && sudo ./maintain.sh $($options -join ' ')"

$servers = Get-Content $hostsFile |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -ne '' -and -not $_.StartsWith('#') }

if (-not $servers) {
    Write-Host "No servers found in $hostsFile" -ForegroundColor Red
    exit 1
}

$results = @()
foreach ($server in $servers) {
    Write-Host ''
    Write-Host "==================== $server ====================" -ForegroundColor Cyan
    ssh -t $server $remoteCommand
    if ($LASTEXITCODE -eq 0) { $status = 'OK' } else { $status = "FAILED (exit code $LASTEXITCODE)" }
    $results += [pscustomobject]@{ Server = $server; Result = $status }
}

Write-Host ''
Write-Host 'Done:' -ForegroundColor Cyan
$results | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

if ($results | Where-Object { $_.Result -ne 'OK' }) { exit 1 }
