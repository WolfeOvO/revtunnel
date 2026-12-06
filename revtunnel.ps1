<#
.SYNOPSIS
    revtunnel - a zero-dependency reverse SSH tunnel runner for Windows.

.DESCRIPTION
    Keeps a reverse SSH tunnel alive: it launches ssh with -R, watches the
    process, and reconnects with exponential backoff when the link drops.
    Optionally it can probe a list of local proxy ports and forward whichever
    one is actually working, which is handy when the local proxy restarts on a
    different port.

    No modules, no external binaries beyond the OpenSSH client shipped with
    Windows 10/11 and Windows Server 2019+.

.PARAMETER Config
    Path to a JSON config file. Defaults to config.json next to this script.

.PARAMETER Once
    Make a single connection attempt, then exit with the ssh exit code.
    Useful for smoke tests and CI.

.PARAMETER DryRun
    Resolve the config and print the ssh command line, but do not connect.

.PARAMETER InstallTask
    Register a scheduled task that starts the tunnel at user logon.

.PARAMETER UninstallTask
    Remove the scheduled task created by -InstallTask.

.PARAMETER Version
    Print the version and exit.

.EXAMPLE
    .\revtunnel.ps1 -DryRun
    .\revtunnel.ps1
    .\revtunnel.ps1 -InstallTask
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Config,
    [switch]$Once,
    [switch]$DryRun,
    [switch]$InstallTask,
    [switch]$UninstallTask,
    [switch]$Version
)

$ErrorActionPreference = 'Stop'

$script:ToolVersion = '1.0.2'
$script:TaskName    = 'revtunnel'
$script:ScriptDir   = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
$script:LogFile     = $null

# Exit codes
$script:ExitOk          = 0
$script:ExitConfig      = 2
$script:ExitSshMissing  = 3
$script:ExitNoProxy     = 4
$script:ExitTaskFailed  = 5

# ----------------------------------------------------------------------------
# Configuration defaults
# ----------------------------------------------------------------------------
function Get-DefaultConfig {
    return [ordered]@{
        remote = [ordered]@{
            host = 'HOST'
            port = 22
            user = 'USER'
        }
        forward = [ordered]@{
            remotePort   = 17890
            bindAddress  = '127.0.0.1'
            localHost    = '127.0.0.1'
            localPort    = 17890
        }
        auth = [ordered]@{
            keyPath   = '%USERPROFILE%\.ssh\id_ed25519'
            keyInline = $null
        }
        localProxyProbe = [ordered]@{
            enabled        = $false
            candidates     = @(17890, 7890, 7891, 7897, 10809, 1080)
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
}

# ----------------------------------------------------------------------------
# Small helpers
# ----------------------------------------------------------------------------
function Expand-Template {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }

    $result = [Environment]::ExpandEnvironmentVariables($Text)

    # [regex]::Replace with a MatchEvaluator works on both PowerShell 5.1 and 7.
    $percentEvaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $name  = $match.Groups[1].Value
        $value = [Environment]::GetEnvironmentVariable($name)

        # Cross-platform niceties so the same config works on Windows and Unix.
        if (-not $value -and $name -eq 'USERPROFILE') { $value = $env:HOME }
        if (-not $value -and $name -eq 'HOME')        { $value = $env:USERPROFILE }
        if (-not $value -and $name -eq 'APPDATA')     { $value = $env:XDG_CONFIG_HOME }

        if ([string]::IsNullOrEmpty($value)) { return $match.Value }
        return $value
    }
    $result = [regex]::Replace($result, '%([A-Za-z_][A-Za-z0-9_]*)%', $percentEvaluator)
    $result = [regex]::Replace($result, '\$\{env:([A-Za-z_][A-Za-z0-9_]*)\}', $percentEvaluator)
    return $result
}

function Resolve-FilePath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $Path }

    $expanded = Expand-Template $Path

    # Configs are written on Windows and may be run on Unix; normalise the
    # separator for the current platform.
    if ($env:OS -ne 'Windows_NT') { $expanded = $expanded -replace '\\', '/' }

    if ([System.IO.Path]::IsPathRooted($expanded)) { return $expanded }
    return (Join-Path $script:ScriptDir $expanded)
}

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('Info', 'Warn', 'Error', 'Debug')]
        [string]$Level = 'Info'
    )

    $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line  = '{0} [{1,-5}] {2}' -f $stamp, $Level.ToUpperInvariant(), $Message

    $color = switch ($Level) {
        'Error' { 'Red' }
        'Warn'  { 'Yellow' }
        'Debug' { 'DarkGray' }
        default { 'Gray' }
    }

    if ((-not $DryRun) -or ($Level -eq 'Error')) {
        try { Write-Host $line -ForegroundColor $color } catch { }
    }

    if ($script:LogFile) {
        try {
            if ((Test-Path $script:LogFile) -and ((Get-Item $script:LogFile).Length -gt 0)) {
                $max = 2MB
                if ($script:LogMaxBytes) { $max = $script:LogMaxBytes }
                if ((Get-Item $script:LogFile).Length -gt $max) { Remove-Item $script:LogFile -Force }
            }
            Add-Content -Path $script:LogFile -Value $line -Encoding UTF8
        } catch { }
    }
}

function ConvertTo-Hashtable {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $h = @{}
        foreach ($k in $InputObject.Keys) { $h[$k] = ConvertTo-Hashtable $InputObject[$k] }
        return $h
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $InputObject.PSObject.Properties) { $h[$p.Name] = ConvertTo-Hashtable $p.Value }
        return $h
    }
    if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [string])) {
        $list = @()
        foreach ($item in $InputObject) { $list += ,(ConvertTo-Hashtable $item) }
        return $list
    }
    return $InputObject
}

function Merge-Config {
    param($Defaults, $User)

    if ($null -eq $User) { return $Defaults }
    if ($User -is [System.Collections.IDictionary]) {
        $out = @{}
        foreach ($k in $Defaults.Keys) { $out[$k] = $Defaults[$k] }
        foreach ($k in $User.Keys) {
            if ($out.ContainsKey($k)) { $out[$k] = Merge-Config $out[$k] $User[$k] }
            else { $out[$k] = $User[$k] }
        }
        return $out
    }
    return $User
}

function Read-TunnelConfig {
    param([string]$Path)

    $file = if ($Path) { Resolve-FilePath $Path } else { Join-Path $script:ScriptDir 'config.json' }

    if (-not (Test-Path -LiteralPath $file)) {
        throw "Config file not found: $file`nCopy config.example.json to config.json and edit it."
    }

    $raw = Get-Content -LiteralPath $file -Raw
    $parsed = $raw | ConvertFrom-Json
    $user = ConvertTo-Hashtable $parsed

    return Merge-Config (Get-DefaultConfig) $user
}

function Assert-Config {
    param($Cfg)

    $problems = @()

    if (-not $Cfg.remote.host -or $Cfg.remote.host -eq 'HOST') { $problems += 'remote.host is not set' }
    if (-not $Cfg.remote.user -or $Cfg.remote.user -eq 'USER') { $problems += 'remote.user is not set' }
    if (-not $Cfg.remote.port) { $problems += 'remote.port is not set' }
    if (-not $Cfg.forward.remotePort) { $problems += 'forward.remotePort is not set' }

    if (-not $Cfg.auth.keyPath -and -not $Cfg.auth.keyInline) {
        $problems += 'either auth.keyPath or auth.keyInline must be provided'
    }

    if ($problems.Count -gt 0) {
        throw ("Invalid config:" + [Environment]::NewLine + '  - ' + ($problems -join ([Environment]::NewLine + '  - ')))
    }
}

# ----------------------------------------------------------------------------
# Networking helpers
# ----------------------------------------------------------------------------
function Test-TcpPort {
    param(
        [string]$HostName,
        [int]$Port,
        [int]$TimeoutMs = 400
    )

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Test-HttpProxy {
    param(
        [string]$HostName,
        [int]$Port,
        [string]$ProbeUrl,
        [int]$TimeoutSeconds = 3
    )

    $uri = [System.Uri]$ProbeUrl
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)) { return $false }
        $client.EndConnect($async)
        $client.ReceiveTimeout = $TimeoutSeconds * 1000

        $request = "GET $ProbeUrl HTTP/1.1`r`nHost: $($uri.Host)`r`nUser-Agent: revtunnel`r`nProxy-Connection: close`r`nConnection: close`r`n`r`n"
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($request)
        $stream = $client.GetStream()
        $stream.Write($bytes, 0, $bytes.Length)

        $buffer = New-Object byte[] 128
        $read = $stream.Read($buffer, 0, $buffer.Length)
        if ($read -le 0) { return $false }

        $statusLine = [System.Text.Encoding]::ASCII.GetString($buffer, 0, $read)
        if ($statusLine -notmatch '^HTTP/\d\.\d\s+(\d{3})') { return $false }
        $code = [int]$Matches[1]
        return ($code -ge 200 -and $code -lt 400)
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Resolve-LocalPort {
    param($Cfg)

    if (-not $Cfg.localProxyProbe.enabled) {
        return [int]$Cfg.forward.localPort
    }

    $candidates = @($Cfg.localProxyProbe.candidates)
    foreach ($candidate in $candidates) {
        $port = [int]$candidate
        if (-not (Test-TcpPort -HostName $Cfg.forward.localHost -Port $port)) { continue }
        if (Test-HttpProxy -HostName $Cfg.forward.localHost -Port $port -ProbeUrl $Cfg.localProxyProbe.probeUrl -TimeoutSeconds ([int]$Cfg.localProxyProbe.timeoutSeconds)) {
            Write-Log "Local proxy detected on $($Cfg.forward.localHost):$port" 'Info'
            return $port
        }
        Write-Log "Port $port is open but did not answer as an HTTP proxy, skipping" 'Debug'
    }

    return $null
}

# ----------------------------------------------------------------------------
# Key handling
# ----------------------------------------------------------------------------
function Set-KeyPermissions {
    param([string]$Path)

    if ($env:OS -eq 'Windows_NT') {
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        # Owner-only FULL control is the Windows equivalent of chmod 600.
        # Granting only (R) here would make the file read-only and break the
        # next write with "Access to the path is denied".
        & icacls $Path /inheritance:r /grant:r "${me}:(F)" *> $null
    } else {
        & chmod 600 $Path 2>$null
    }
}

function Write-KeyFile {
    param([string]$Path, [string]$Body)

    if (Test-Path -LiteralPath $Path) {
        # Repair permissions left behind by older versions (owner had read-only).
        try { Set-KeyPermissions -Path $Path } catch { }
    }

    try {
        [System.IO.File]::WriteAllText($Path, $Body)
    } catch [System.UnauthorizedAccessException] {
        try {
            Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
        } catch {
            throw "Cannot overwrite '$Path'. Another process is using it, or its permissions deny write. Close other tunnel windows and delete the file manually, then start again."
        }
        [System.IO.File]::WriteAllText($Path, $Body)
    }

    Set-KeyPermissions -Path $Path
}

function Resolve-KeyPath {
    param($Cfg)

    if ($Cfg.auth.keyInline) {
        $target = Resolve-FilePath $Cfg.auth.keyPath
        $dir = Split-Path -Parent $target
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }

        $body = [string]$Cfg.auth.keyInline
        if (-not $body.EndsWith("`n")) { $body += "`n" }
        $body = $body -replace "`r`n", "`n"

        Write-KeyFile -Path $target -Body $body

        Write-Log "Wrote inline key to $target" 'Debug'
        return $target
    }

    $path = Resolve-FilePath $Cfg.auth.keyPath
    if (-not (Test-Path -LiteralPath $path)) {
        throw "SSH key not found: $path"
    }
    return $path
}

# ----------------------------------------------------------------------------
# ssh command assembly
# ----------------------------------------------------------------------------
function New-SshArgumentList {
    param($Cfg, [string]$KeyPath, [int]$LocalPort)

    $arguments = New-Object System.Collections.Generic.List[string]
    $null = $arguments.Add('-p'); $null = $arguments.Add([string]$Cfg.remote.port)
    $null = $arguments.Add('-i'); $null = $arguments.Add($KeyPath)
    $null = $arguments.Add('-o'); $null = $arguments.Add('IdentitiesOnly=yes')

    foreach ($option in @($Cfg.ssh.extraOptions)) {
        if ([string]::IsNullOrWhiteSpace($option)) { continue }
        $null = $arguments.Add('-o'); $null = $arguments.Add($option)
    }

    $bind = $Cfg.forward.bindAddress
    if ([string]::IsNullOrWhiteSpace($bind)) { $bind = '127.0.0.1' }
    $forwardSpec = '{0}:{1}:{2}:{3}' -f $bind, $Cfg.forward.remotePort, $Cfg.forward.localHost, $LocalPort

    $null = $arguments.Add('-N')
    $null = $arguments.Add('-R'); $null = $arguments.Add($forwardSpec)
    $null = $arguments.Add(('{0}@{1}' -f $Cfg.remote.user, $Cfg.remote.host))

    return $arguments
}

function Format-CommandLine {
    param([string]$Executable, $Arguments)

    $parts = @($Executable)
    foreach ($a in $Arguments) {
        if ($a -match '[\s"]') { $parts += ('"' + ($a -replace '"', '\"') + '"') } else { $parts += $a }
    }
    return ($parts -join ' ')
}

# ----------------------------------------------------------------------------
# Scheduled task management
# ----------------------------------------------------------------------------
function Install-LogonTask {
    param([string]$ScriptPath)

    if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
        throw 'Register-ScheduledTask is not available on this system.'
    }

    $hostPath = (Get-Process -Id $PID).Path
    $argument = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $ScriptPath

    $action   = New-ScheduledTaskAction -Execute $hostPath -Argument $argument -WorkingDirectory $script:ScriptDir
    $trigger  = New-ScheduledTaskTrigger -AtLogOn
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    $settings.RestartInterval = (New-TimeSpan -Minutes 1)
    $settings.RestartCount = 999

    Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger -Settings $settings `
        -Description 'Keeps a reverse SSH tunnel alive (revtunnel).' -Force | Out-Null

    Write-Log "Scheduled task '$($script:TaskName)' registered (runs at logon)." 'Info'
}

function Uninstall-LogonTask {
    $existing = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
    if (-not $existing) {
        Write-Log "Scheduled task '$($script:TaskName)' does not exist." 'Warn'
        return
    }

    Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
    Write-Log "Scheduled task '$($script:TaskName)' removed." 'Info'
}

# ----------------------------------------------------------------------------
# Main loop
# ----------------------------------------------------------------------------
function Start-Tunnel {
    param($Cfg, [bool]$SingleAttempt)

    $sshName = $Cfg.ssh.executable
    $sshCmd = Get-Command $sshName -ErrorAction SilentlyContinue
    if (-not $sshCmd) {
        Write-Log "SSH client '$sshName' not found. Install the Windows optional feature 'OpenSSH Client'." 'Error'
        exit $script:ExitSshMissing
    }
    $sshExe = $sshCmd.Source

    $keyPath = Resolve-KeyPath $Cfg
    $attempt = 0

    $probeNoteShown = $false
    while ($true) {
        $attempt++

        if ($DryRun) {
            # A preview must not depend on a live local port.
            $localPort = [int]$Cfg.forward.localPort
            if ($Cfg.localProxyProbe.enabled -and -not $probeNoteShown) {
                $probeNoteShown = $true
                Write-Host 'Note: localProxyProbe is enabled. The preview uses forward.localPort;' -ForegroundColor DarkGray
                Write-Host '      the real run picks the first candidate that answers.' -ForegroundColor DarkGray
            }
        } else {
            $localPort = Resolve-LocalPort $Cfg
        }

        if (-not $localPort) {
            Write-Log 'No usable local port for the forward target was found.' 'Error'
            if ($SingleAttempt) { return $script:ExitNoProxy }
            Write-Log "Re-checking in $($Cfg.retry.maxSeconds)s" 'Warn'
            Start-Sleep -Seconds ([int]$Cfg.retry.maxSeconds)
            continue
        }

        $arguments = @(New-SshArgumentList -Cfg $Cfg -KeyPath $keyPath -LocalPort $localPort)

        if ($DryRun) {
            Write-Host ''
            Write-Host 'Resolved command:' -ForegroundColor Cyan
            Write-Host ('  ' + (Format-CommandLine -Executable $sshExe -Arguments $arguments))
            Write-Host ''
            return $script:ExitOk
        }

        Write-Log ("Attempt {0}: {1}@{2}:{3}  forward {4}:{5} -> {6}:{7}" -f `
            $attempt, $Cfg.remote.user, $Cfg.remote.host, $Cfg.remote.port, `
            $Cfg.forward.bindAddress, $Cfg.forward.remotePort, $Cfg.forward.localHost, $localPort) 'Info'

        & $sshExe @arguments 2>&1 | ForEach-Object {
            $text = [string]$_.ToString().Trim()
            if ($text) { Write-Log $text 'Info' }
        }
        $exitCode = $LASTEXITCODE

        if ($SingleAttempt) {
            Write-Log "ssh exited with code $exitCode" 'Info'
            return $exitCode
        }

        if ($exitCode -eq 0) {
            Write-Log 'Tunnel closed normally.' 'Warn'
        } else {
            Write-Log "Tunnel dropped (ssh exit $exitCode)." 'Warn'
            if ($attempt -eq 3) {
                Write-Log 'If this repeats: check that the remote port is not already in use and that the SSH key is authorised.' 'Warn'
            }
        }

        $delay = [double]$Cfg.retry.initialSeconds * [Math]::Pow([double]$Cfg.retry.factor, [Math]::Max(0, $attempt - 1))
        $delay = [Math]::Min([double]$Cfg.retry.maxSeconds, $delay)
        if ($Cfg.retry.jitter) {
            $delay = $delay * (0.8 + (Get-Random -Minimum 0 -Maximum 41) / 100.0)
        }
        $delay = [int][Math]::Round($delay)
        if ($delay -lt 1) { $delay = 1 }

        Write-Log "Reconnecting in ${delay}s" 'Debug'
        Start-Sleep -Seconds $delay
    }
}

# ----------------------------------------------------------------------------
# Entry point
# ----------------------------------------------------------------------------
if ($Version) {
    Write-Output "revtunnel $($script:ToolVersion)"
    exit $script:ExitOk
}

try {
    $configPath = if ($Config) { Resolve-FilePath $Config } else { Join-Path $script:ScriptDir 'config.json' }
    $cfg = Read-TunnelConfig $Config
    Assert-Config $cfg

    $logPath = Resolve-FilePath $cfg.log.path
    if ($logPath) {
        $script:LogFile = $logPath
        $script:LogMaxBytes = [long]$cfg.log.maxBytes
        $logDir = Split-Path -Parent $logPath
        if ($logDir -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    }
} catch {
    Write-Host ''
    Write-Host 'Configuration error:' -ForegroundColor Red
    Write-Host ('  ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host ''
    Write-Host 'See config.example.json and README.md for the expected layout.' -ForegroundColor Yellow
    exit $script:ExitConfig
}

if ($InstallTask) {
    try {
        Install-LogonTask -ScriptPath (Join-Path $script:ScriptDir 'revtunnel.ps1')
        exit $script:ExitOk
    } catch {
        Write-Log $_.Exception.Message 'Error'
        exit $script:ExitTaskFailed
    }
}

if ($UninstallTask) {
    try {
        Uninstall-LogonTask
        exit $script:ExitOk
    } catch {
        Write-Log $_.Exception.Message 'Error'
        exit $script:ExitTaskFailed
    }
}

Write-Log "revtunnel $($script:ToolVersion) starting (config: $configPath)" 'Info'
exit (Start-Tunnel -Cfg $cfg -SingleAttempt ([bool]$Once))
