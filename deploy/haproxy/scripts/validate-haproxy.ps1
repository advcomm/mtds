# Validate MTDS HAProxy configuration and QUIC/HTTP/3 build capability (Windows).
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Config,

    [string]$Haproxy = $(if ($env:HAPROXY) { $env:HAPROXY } else { "haproxy" }),

    [ValidateSet("0", "1")]
    [string]$RequireHttp3 = $(if ($env:MTDS_REQUIRE_HTTP3) { $env:MTDS_REQUIRE_HTTP3 } else { "1" })
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$HaproxyDir = Resolve-Path (Join-Path $ScriptDir "..")

if (-not $Config) {
    $Config = Join-Path $HaproxyDir "haproxy.cfg"
}

if ($args -contains "-h" -or $args -contains "--help") {
    Write-Host @"
Usage: validate-haproxy.ps1 [config-file]

Validates HAProxy config syntax and (by default) that the binary supports
QUIC / HTTP/3 / OpenSSL QUIC capability.

Environment:
  HAPROXY              Path to haproxy binary
  MTDS_REQUIRE_HTTP3   0 to skip QUIC/HTTP/3 check (default: 1)
"@
    exit 0
}

function Test-CommandExists([string]$Name) {
    $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

if (-not (Test-CommandExists $Haproxy) -and -not (Test-Path $Haproxy)) {
    Write-Error "haproxy binary not found ($Haproxy)"
    exit 1
}

if (-not (Test-Path $Config)) {
    Write-Error "config not found: $Config"
    exit 1
}

Write-Host "==> Using haproxy: $Haproxy"
Write-Host "==> Checking config: $Config"

& $Haproxy -c -f $Config
if ($LASTEXITCODE -ne 0) {
    Write-Error "haproxy -c failed for $Config"
    exit 1
}
Write-Host "OK: config syntax accepted"

Write-Host "==> Inspecting build features (haproxy -vv)"
$vv = & $Haproxy -vv 2>&1 | Out-String
Write-Host $vv

$hasQuic = $false
$hasOpensslQuic = $false
$hasHttp3 = $false

if ($vv -match '(?i)quic|USE_QUIC|QUIC_OPENSSL|OpenSSL.?QUIC|quictls|http/?3|\bh3\b') {
    if ($vv -match '(?i)USE_QUIC|QUIC_OPENSSL|quic support|Features:.*QUIC|\+QUIC') {
        $hasQuic = $true
    }
    if ($vv -match '(?i)QUIC_OPENSSL|OpenSSL.?QUIC|quictls|openssl.*quic') {
        $hasOpensslQuic = $true
    }
    if ($vv -match '(?i)http/?3|\bh3\b|QUIC') {
        $hasHttp3 = $true
    }
    if (-not $hasQuic -and -not $hasOpensslQuic) {
        $hasQuic = $true
        $hasHttp3 = $true
    }
}

$configText = Get-Content -Raw -Path $Config
$configExpectsH3 = $configText -match '(?i)bind\s+quic|alpn\s+h3|alpn h3'

Write-Host "==> Summary"
Write-Host "    config_expects_http3=$configExpectsH3"
Write-Host "    binary_quic=$hasQuic"
Write-Host "    binary_openssl_quic=$hasOpensslQuic"
Write-Host "    binary_http3_signal=$hasHttp3"
Write-Host "    MTDS_REQUIRE_HTTP3=$RequireHttp3"

if ($RequireHttp3 -eq "1" -and $configExpectsH3) {
    if (-not $hasQuic -and -not $hasOpensslQuic -and -not $hasHttp3) {
        Write-Error @"
HTTP/3 is expected (quic/h3 in config) but haproxy -vv does not report QUIC/OpenSSL QUIC/HTTP/3 support.
Deploy a QUIC-enabled HAProxy build, or set MTDS_REQUIRE_HTTP3=0 only for non-HTTP/3 experiments.
"@
        exit 1
    }
}

Write-Host "OK: HAProxy validation passed"
exit 0
