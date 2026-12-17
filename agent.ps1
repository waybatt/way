# Way Agent - Windows PowerShell 5.1+
# MoonlightWeb localhost API'sinden PIN alir; Render'a yalniz PIN'i gonderir.
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

# Eski PowerShell profilinden kalan scriptblock TLS callback'ini kesin olarak temizle.
[Net.ServicePointManager]::ServerCertificateValidationCallback = $null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Write-Host "Way Agent surumu: 2026-12-18-httpclient-clean"


$configPath = Join-Path $PSScriptRoot "agent-config.json"
if (-not (Test-Path $configPath)) {
  Write-Host "agent-config.json bulunamadi."
  Read-Host "Cikmak icin Enter"
  exit 1
}
$config = Get-Content -Raw -Encoding UTF8 $configPath | ConvertFrom-Json
if (-not $config.agentKey -or -not $config.relayUrl) {
  Write-Host "agent-config.json icinde agentKey ve relayUrl gerekli."
  Read-Host "Cikmak icin Enter"
  exit 1
}

# Tum HTTP trafigi .NET HttpClient ile yapilir. PowerShell scriptblock TLS callback yoktur.
if (-not ("WayHttpClient" -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Net.Http;
using System.Net.Security;
public static class WayHttpClient {
  static readonly HttpClient Client;
  static WayHttpClient() {
    var handler = new HttpClientHandler();
    handler.ServerCertificateCustomValidationCallback = (request, certificate, chain, errors) =>
      request.RequestUri.IsLoopback || errors == SslPolicyErrors.None;
    Client = new HttpClient(handler);
    Client.Timeout = TimeSpan.FromSeconds(40);
  }
  public static string Send(string method, string url, string body, string headerName, string headerValue) {
    var request = new HttpRequestMessage(new HttpMethod(method), url);
    if (body != null) request.Content = new StringContent(body, System.Text.Encoding.UTF8, "application/json");
    if (!String.IsNullOrEmpty(headerName)) request.Headers.TryAddWithoutValidation(headerName, headerValue);
    var response = Client.SendAsync(request).GetAwaiter().GetResult();
    var responseBody = response.Content.ReadAsStringAsync().GetAwaiter().GetResult();
    return ((int)response.StatusCode).ToString() + "\n" + responseBody;
  }
}
'@
}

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
$agentKey = [string]$config.agentKey

function Invoke-WayHttp([string]$method, [string]$url, [string]$body, [string]$headerName, [string]$headerValue) {
  $raw = [WayHttpClient]::Send($method, $url, $body, $headerName, $headerValue)
  $parts = $raw -split ([string][char]10), 2
  $status = [int]$parts[0].Trim()
  $responseBody = if ($parts.Count -gt 1) { $parts[1] } else { "" }
  return [pscustomobject]@{ Status = $status; Body = $responseBody }
}

function Get-LocalPin {
  $script:stage = "MoonlightWeb admin token"
  $tokenResponse = Invoke-WayHttp "GET" "$panel/api/admin/token" $null "" ""
  if ($tokenResponse.Status -ne 200) { throw "Admin token HTTP $($tokenResponse.Status): $($tokenResponse.Body)" }
  $tokenReply = $tokenResponse.Body | ConvertFrom-Json
  if (-not $tokenReply.token) { throw "MoonlightWeb admin token alinamadi." }

  $script:stage = "MoonlightWeb PIN API"
  $pinResponse = Invoke-WayHttp "POST" "$panel/api/admin/pin/generate" "{}" "X-MW-Admin-Key" ([string]$tokenReply.token)
  if ($pinResponse.Status -lt 200 -or $pinResponse.Status -ge 300) { throw "PIN API HTTP $($pinResponse.Status): $($pinResponse.Body)" }
  $reply = $pinResponse.Body | ConvertFrom-Json
  $pin = ([string]$reply.pin -replace "[\s-]", "")
  if ($pin -notmatch '^\d{4,8}$') { throw "MoonlightWeb gecerli bir PIN dondurmedi." }
  return $pin
}

Write-Host "Way Agent calisiyor. MoonlightWeb localhost API bekleniyor..."
Write-Host "Durdurmak icin Ctrl+C."
while ($true) {
  try {
    $stage = "Render Agent baglantisi: $relay/agent/next"
    $next = Invoke-WayHttp "GET" "$relay/agent/next" $null "X-Way-Agent-Key" $agentKey
    if ($next.Status -eq 200 -and $next.Body) {
      $payload = $next.Body | ConvertFrom-Json
      if ($payload.job -and $payload.job.id) {
        $jobId = [string]$payload.job.id
        try {
          $pin = Get-LocalPin
          $resultBody = @{ id = $jobId; pin = $pin } | ConvertTo-Json -Compress
        } catch {
          Write-Host ("PIN olusturma hatasi: " + $_.Exception.Message)
          $resultBody = @{ id = $jobId; error = "local_generation_failed" } | ConvertTo-Json -Compress
        }
        $stage = "PIN sonucunu Render'a gonderme"
        $result = Invoke-WayHttp "POST" "$relay/agent/result" $resultBody "X-Way-Agent-Key" $agentKey
        if ($result.Status -lt 200 -or $result.Status -ge 300) { throw "Render result HTTP $($result.Status): $($result.Body)" }
      }
    } elseif ($next.Status -ne 204) {
      throw "Render agent/next HTTP $($next.Status): $($next.Body)"
    }
  } catch {
    Write-Host ("HATA [" + $stage + "]: " + $_.Exception.Message)
    if ($_.Exception.InnerException) { Write-Host ("Ayrinti: " + $_.Exception.InnerException.Message) }
    Start-Sleep -Seconds 4
  }
}
