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
# Onceki surumden ayni PowerShell surecine kalmis scriptblock callback varsa temizle.
[Net.ServicePointManager]::ServerCertificateValidationCallback = $null
# Yerel MoonlightWeb istekleri icin ayri HttpClient; Render istekleri normal TLS dogrulamasini kullanir.
if (-not ("WayLocalHttp" -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Threading.Tasks;
public static class WayLocalHttp {
  static readonly HttpClient Client;
  static WayLocalHttp() {
    var handler = new HttpClientHandler();
    handler.ServerCertificateCustomValidationCallback = (request, certificate, chain, errors) =>
      request.RequestUri.IsLoopback || errors == SslPolicyErrors.None;
    Client = new HttpClient(handler);
    Client.Timeout = TimeSpan.FromSeconds(15);
  }
  public static string Get(string url) {
    return Client.GetStringAsync(url).GetAwaiter().GetResult();
  }
  public static string Post(string url, string body, string token, string origin) {
    var request = new HttpRequestMessage(HttpMethod.Post, url);
    request.Content = new StringContent(body, System.Text.Encoding.UTF8, "application/json");
    request.Headers.Add("X-MW-Admin-Key", token);
    request.Headers.Add("Origin", origin);
    request.Headers.Add("Accept", "application/json");
    var response = Client.SendAsync(request).GetAwaiter().GetResult();
    response.EnsureSuccessStatusCode();
    return response.Content.ReadAsStringAsync().GetAwaiter().GetResult();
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
$agentHeaders = @{ "X-Way-Agent-Key" = [string]$config.agentKey }

function Get-LocalPin {
  $script:stage = "MoonlightWeb admin token: $panel/api/admin/token"
  $tokenReply = [WayLocalHttp]::Get("$panel/api/admin/token") | ConvertFrom-Json
  if (-not $tokenReply.token) { throw "MoonlightWeb admin token alinamadi." }
  $script:stage = "MoonlightWeb PIN API: $panel/api/admin/pin/generate"
  $reply = [WayLocalHttp]::Post("$panel/api/admin/pin/generate", "{}", [string]$tokenReply.token, $panel) | ConvertFrom-Json
  $pin = ([string]$reply.pin -replace "[\s-]", "")
  if ($pin -notmatch '^\d{4,8}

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
) { throw "MoonlightWeb gecerli bir PIN dondurmedi." }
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
