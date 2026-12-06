<#
.SYNOPSIS
    Interactive setup helper for revtunnel.

.DESCRIPTION
    Asks a handful of questions, writes config.json next to this script, and
    optionally registers the logon scheduled task. Run it once; afterwards use
    revtunnel.ps1 directly.

.EXAMPLE
    .\install.ps1
#>
#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$scriptDir   = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
$configPath  = Join-Path $scriptDir 'config.json'
$tunnelPath  = Join-Path $scriptDir 'revtunnel.ps1'

function Read-Default {
    param([string]$Prompt, [string]$Default)
    $answer = Read-Host ("{0} [{1}]" -f $Prompt, $Default)
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return $answer.Trim()
}

Write-Host ''
Write-Host 'revtunnel setup' -ForegroundColor Cyan
Write-Host '----------------' -ForegroundColor Cyan
Write-Host ''

if (-not (Test-Path -LiteralPath $tunnelPath)) {
    Write-Host "revtunnel.ps1 is missing from $scriptDir" -ForegroundColor Red
    exit 1
}

if (Test-Path -LiteralPath $configPath) {
    $overwrite = Read-Host 'config.json already exists. Overwrite it? (y/N)'
    if ($overwrite -notmatch '^(y|yes)$') {
        Write-Host 'Nothing changed.' -ForegroundColor Yellow
        exit 0
    }
}

$host_    = Read-Default 'Remote host' 'HOST'
$user     = Read-Default 'Remote user' 'USER'
$port     = Read-Default 'Remote SSH port' '22'
$rPort    = Read-Default 'Port to open on the remote host' '17890'
$lPort    = Read-Default 'Local port to forward to' $rPort
$keyPath  = Read-Default 'Private key path' '%USERPROFILE%\.ssh\id_ed25519'

$probeAnswer = Read-Host 'Probe several local proxy ports instead of a fixed one? (y/N)'
$probeEnabled = $probeAnswer -match '^(y|yes)$'

$config = [ordered]@{
    remote = [ordered]@{
        host = $host_
        port = [int]$port
        user = $user
    }
    forward = [ordered]@{
        remotePort  = [int]$rPort
        bindAddress = '127.0.0.1'
        localHost   = '127.0.0.1'
        localPort   = [int]$lPort
    }
    auth = [ordered]@{
        keyPath   = $keyPath
        keyInline = $null
    }
    localProxyProbe = [ordered]@{
        enabled        = $probeEnabled
        candidates     = @([int]$lPort, 17890, 7890, 7891, 7897, 10809, 1080) | Select-Object -Unique
        probeUrl       = 'http://www.gstatic.com/generate_204'
        timeoutSeconds = 3
    }
    retry = [ordered]@{
        initialSeconds = 5
        maxSeconds     = 30
        factor         = 1.5
        jitter         = $true
    }
    log = [ordered]@{
        path     = 'revtunnel.log'
        maxBytes = 2097152
    }
    ssh = [ordered]@{
        executable = 'ssh.exe'
        extraOptions = @(
            'ServerAliveInterval=15',
            'ServerAliveCountMax=3',
            'ExitOnForwardFailure=yes',
            'ConnectTimeout=10',
            'StrictHostKeyChecking=accept-new'
        )
    }
}

$json = $config | ConvertTo-Json -Depth 6
Set-Content -Path $configPath -Value $json -Encoding UTF8
Write-Host ''
Write-Host "Wrote $configPath" -ForegroundColor Green

Write-Host ''
Write-Host 'Dry run:' -ForegroundColor Cyan
& $tunnelPath -DryRun

Write-Host ''
$taskAnswer = Read-Host 'Register a scheduled task so it starts at logon? (y/N)'
if ($taskAnswer -match '^(y|yes)$') {
    & $tunnelPath -InstallTask
}

Write-Host ''
Write-Host 'Done. Start the tunnel with:' -ForegroundColor Cyan
Write-Host "  $tunnelPath"
Write-Host 'or double-click revtunnel.cmd' -ForegroundColor Cyan
Write-Host ''
