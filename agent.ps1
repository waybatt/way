# Way Agent - Windows PowerShell 5.1+
# MoonlightWeb localhost API'sinden PIN alir; Render'a yalniz PIN'i gonderir.
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$configPath = Join-Path $PSScriptRoot "agent-config.json"
if (-not (Test-Path $configPath)) {
  Write-Host "agent-config.json bulunamadi. agent-config.example.json dosyasini kopyalayip agent-config.json yapin."
  Read-Host "Cikmak icin Enter"
  exit 1
}
$config = Get-Content -Raw -Encoding UTF8 $configPath | ConvertFrom-Json
if (-not $config.agentKey -or -not $config.relayUrl) {
  Write-Host "agent-config.json icinde agentKey ve relayUrl gerekli."
  Read-Host "Cikmak icin Enter"
  exit 1
}

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
# TLS callback'i PowerShell scriptblock yerine .NET kodunda calistir; arka plan thread/runspace hatasini onler.
if (-not ("WayCertificateValidation" -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public static class WayCertificateValidation {
  public static bool Validate(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
    HttpWebRequest request = sender as HttpWebRequest;
    if (request != null && request.RequestUri != null && request.RequestUri.IsLoopback) return true;
    return errors == SslPolicyErrors.None;
  }
}
'@
}
[Net.ServicePointManager]::ServerCertificateValidationCallback = [System.Net.Security.RemoteCertificateValidationCallback]([WayCertificateValidation]::Validate)

$relay = $config.relayUrl.TrimEnd("/")
$panelPort = 443
if ($config.panelPort) { $panelPort = [int]$config.panelPort }
else {
  $settingsPath = Join-Path $env:APPDATA "MoonlightWeb\MoonlightWeb\server.json"
  if (Test-Path $settingsPath) {
    try {
      $settings = Get-Content -Raw -Encoding UTF8 $settingsPath | ConvertFrom-Json
      if ($settings.https_port) { $panelPort = [int]$settings.https_port }
    } catch {}
  }
}
$panel = "https://127.0.0.1:$panelPort"
$agentHeaders = @{ "X-Way-Agent-Key" = [string]$config.agentKey }

function Get-LocalPin {
  $script:stage = "MoonlightWeb admin token: $panel/api/admin/token"
  $tokenReply = Invoke-RestMethod -Uri "$panel/api/admin/token" -Method Get -TimeoutSec 10
  if (-not $tokenReply.token) { throw "MoonlightWeb admin token alinamadi." }
  $script:stage = "MoonlightWeb PIN API: $panel/api/admin/pin/generate"
  $headers = @{
    "Content-Type" = "application/json"
    "X-MW-Admin-Key" = [string]$tokenReply.token
    "Origin" = $panel
    "Accept" = "application/json"
  }
  $reply = Invoke-RestMethod -Uri "$panel/api/admin/pin/generate" -Method Post -Headers $headers -Body "{}" -TimeoutSec 15
  $pin = ([string]$reply.pin -replace "[\s-]", "")
  if ($pin -notmatch '^\d{4,8}$') { throw "MoonlightWeb gecerli bir PIN dondurmedi." }
  return $pin
}

Write-Host "Way Agent calisiyor. MoonlightWeb localhost API bekleniyor..."
Write-Host "Durdurmak icin Ctrl+C."
while ($true) {
  try {
    $stage = "Render Agent baglantisi: $relay/agent/next"
    $next = Invoke-WebRequest -Uri "$relay/agent/next" -Method Get -Headers $agentHeaders -TimeoutSec 30 -UseBasicParsing
    if ($next.StatusCode -eq 200 -and $next.Content) {
      $payload = $next.Content | ConvertFrom-Json
      if ($payload.job -and $payload.job.id) {
        $jobId = [string]$payload.job.id
        try {
          $pin = Get-LocalPin
          $result = @{ id = $jobId; pin = $pin } | ConvertTo-Json -Compress
        } catch {
          Write-Host ("PIN olusturma hatasi: " + $_.Exception.Message)
          $result = @{ id = $jobId; error = "local_generation_failed" } | ConvertTo-Json -Compress
        }
        $stage = "PIN sonucunu Render'a gonderme: $relay/agent/result"
        Invoke-RestMethod -Uri "$relay/agent/result" -Method Post -Headers $agentHeaders -ContentType "application/json" -Body $result -TimeoutSec 15 | Out-Null
      }
    }
  } catch {
    Write-Host ("HATA [" + $stage + "]: " + $_.Exception.Message)
    if ($_.Exception.InnerException) { Write-Host ("Ayrinti: " + $_.Exception.InnerException.Message) }
    if ($_.Exception.Response) { try { Write-Host ("HTTP durum: " + [int]$_.Exception.Response.StatusCode) } catch {} }
    Start-Sleep -Seconds 4
  }
}
