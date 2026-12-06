<#
.SYNOPSIS
    Minimal smoke tests for revtunnel. No Pester, no dependencies.

.DESCRIPTION
    Runs the checks that catch the mistakes this project has actually made:
    a non-ASCII character sneaking into a .ps1, a syntax error, a broken
    example config, and a dry run that cannot resolve an ssh command.

    Exits 0 when everything passes, 1 otherwise.

.EXAMPLE
    pwsh -NoProfile -File tests/smoke.ps1
#>
#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$testsDir  = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$root      = Split-Path -Parent $testsDir
$failures  = New-Object System.Collections.Generic.List[string]
$passes    = 0

function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) {
        $script:passes++
        Write-Host ("  PASS  {0}" -f $Name) -ForegroundColor Green
    } else {
        $script:failures.Add($Name)
        Write-Host ("  FAIL  {0}" -f $Name) -ForegroundColor Red
    }
}

Write-Host ''
Write-Host 'revtunnel smoke tests' -ForegroundColor Cyan
Write-Host ''

# 1. Every PowerShell file must parse.
$scripts = Get-ChildItem -Path $root -Recurse -Filter '*.ps1' -File
foreach ($file in $scripts) {
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors)
    Assert-True ($errors.Count -eq 0) ("parses: " + $file.Name)
}

# 2. Every PowerShell file must be pure ASCII (PowerShell 5.1 reads ANSI).
foreach ($file in $scripts) {
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    $bad = @($bytes | Where-Object { $_ -gt 127 })
    Assert-True ($bad.Count -eq 0) ("ascii-only: " + $file.Name)
}

# 3. config.example.json must be valid JSON with the expected shape.
$examplePath = Join-Path $root 'config.example.json'
Assert-True (Test-Path -LiteralPath $examplePath) 'config.example.json exists'
$example = Get-Content -LiteralPath $examplePath -Raw | ConvertFrom-Json
Assert-True ($null -ne $example.remote.host) 'example has remote.host'
Assert-True ($null -ne $example.forward.remotePort) 'example has forward.remotePort'

# 4. -Version works.
$tunnel = Join-Path $root 'revtunnel.ps1'
$versionOut = & $tunnel -Version *>&1 | Out-String
Assert-True ($versionOut -match 'revtunnel \d+\.\d+\.\d+') '-Version prints a version'

# 5. -DryRun resolves an ssh command.
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('revtunnel-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
try {
    $keyFile = Join-Path $tempDir 'id_test'
    Set-Content -Path $keyFile -Value '-----BEGIN OPENSSH PRIVATE KEY-----' -Encoding ASCII

    $sshName = 'ssh.exe'
    if (Get-Command ssh -ErrorAction SilentlyContinue) { $sshName = 'ssh' }

    $cfg = [ordered]@{
        remote = [ordered]@{ host = '127.0.0.1'; port = 22; user = 'tester' }
        forward = [ordered]@{ remotePort = 17890; bindAddress = '127.0.0.1'; localHost = '127.0.0.1'; localPort = 17890 }
        auth = [ordered]@{ keyPath = $keyFile; keyInline = $null }
        log = [ordered]@{ path = (Join-Path $tempDir 'test.log'); maxBytes = 1048576 }
        ssh = [ordered]@{ executable = $sshName; extraOptions = @('ConnectTimeout=5') }
    }
    $cfgPath = Join-Path $tempDir 'config.json'
    $cfg | ConvertTo-Json -Depth 6 | Set-Content -Path $cfgPath -Encoding UTF8

    $dryOut = & $tunnel -Config $cfgPath -DryRun *>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) '-DryRun exits 0'
    Assert-True ($dryOut -match 'Resolved command') '-DryRun prints the command'
    Assert-True ($dryOut -match '-R 127\.0\.0\.1:17890:127\.0\.0\.1:17890') '-DryRun builds the -R spec'
    Assert-True ($dryOut -match 'tester@127\.0\.0\.1') '-DryRun builds user@host'

    # 5b. -DryRun must not depend on a live local port (regression: it used to
    #     probe, find nothing, and loop forever).
    $probeCfg = [ordered]@{
        remote  = [ordered]@{ host = '127.0.0.1'; port = 22; user = 'tester' }
        forward = [ordered]@{ remotePort = 17890; bindAddress = '127.0.0.1'; localHost = '127.0.0.1'; localPort = 19999 }
        auth    = [ordered]@{ keyPath = $keyFile; keyInline = $null }
        localProxyProbe = [ordered]@{ enabled = $true; candidates = @(19999); probeUrl = 'http://127.0.0.1/'; timeoutSeconds = 1 }
        log = [ordered]@{ path = (Join-Path $tempDir 'probe.log'); maxBytes = 1048576 }
        ssh = [ordered]@{ executable = $sshName; extraOptions = @('ConnectTimeout=5') }
    }
    $probePath = Join-Path $tempDir 'probe.json'
    $probeCfg | ConvertTo-Json -Depth 6 | Set-Content -Path $probePath -Encoding UTF8

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $probeOut = & $tunnel -Config $probePath -DryRun *>&1 | Out-String
    $sw.Stop()
    Assert-True ($sw.Elapsed.TotalSeconds -lt 20) '-DryRun does not block on proxy probing'
    Assert-True ($probeOut -match '-R 127\.0\.0\.1:17890:127\.0\.0\.1:19999') '-DryRun falls back to forward.localPort'

    # 6. A config without a host must fail with exit code 2.
    $badCfg = [ordered]@{
        remote  = [ordered]@{ host = 'HOST'; port = 22; user = 'tester' }
        forward = [ordered]@{ remotePort = 17890; bindAddress = '127.0.0.1'; localHost = '127.0.0.1'; localPort = 17890 }
        auth    = [ordered]@{ keyPath = $keyFile; keyInline = $null }
        ssh     = [ordered]@{ executable = $sshName; extraOptions = @('ConnectTimeout=5') }
    }
    $badPath = Join-Path $tempDir 'bad.json'
    $badCfg | ConvertTo-Json -Depth 6 | Set-Content -Path $badPath -Encoding UTF8
    & $tunnel -Config $badPath -DryRun *> $null
    Assert-True ($LASTEXITCODE -eq 2) 'invalid config exits 2'
} finally {
    Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($failures.Count -gt 0) {
    Write-Host ("{0} passed, {1} failed" -f $passes, $failures.Count) -ForegroundColor Red
    foreach ($f in $failures) { Write-Host ("  - " + $f) -ForegroundColor Red }
    exit 1
}

Write-Host ("All {0} checks passed." -f $passes) -ForegroundColor Green
exit 0
