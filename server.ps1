param(
  [int]$Port = 4430,
  [string]$WebRoot = "frontend"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$mime = @{
  ".html" = "text/html; charset=utf-8"
  ".css"  = "text/css; charset=utf-8"
  ".js"   = "application/javascript; charset=utf-8"
  ".json" = "application/json; charset=utf-8"
  ".svg"  = "image/svg+xml"
  ".png"  = "image/png"
  ".jpg"  = "image/jpeg"
  ".jpeg" = "image/jpeg"
  ".ico"  = "image/x-icon"
}

function Write-JsonResponse {
  param($Response, [string]$Json, [int]$StatusCode = 200)
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($Json)
  $Response.StatusCode = $StatusCode
  $Response.ContentType = "application/json; charset=utf-8"
  $Response.ContentLength64 = $bytes.Length
  $Response.OutputStream.Write($bytes, 0, $bytes.Length)
  $Response.OutputStream.Close()
}

function Get-QueryParam {
  param($Request, [string]$Name, [string]$Default = "")
  $v = $Request.QueryString[$Name]
  if ([string]::IsNullOrWhiteSpace($v)) { return $Default }
  return $v
}

function Get-SparkData {
  param([string]$Symbols, [string]$Range = "1mo", [string]$Interval = "1d")
  $url = "https://query1.finance.yahoo.com/v7/finance/spark?symbols=$([uri]::EscapeDataString($Symbols))&range=$([uri]::EscapeDataString($Range))&interval=$([uri]::EscapeDataString($Interval))"
  $resp = Invoke-WebRequest -Uri $url -Headers @{"User-Agent"="Mozilla/5.0";"Accept"="application/json"} -UseBasicParsing
  return ($resp.Content | ConvertFrom-Json)
}

function Handle-Quote {
  param($Request, $Response)
  $symbols = Get-QueryParam -Request $Request -Name "symbols"
  if ([string]::IsNullOrWhiteSpace($symbols)) {
    Write-JsonResponse -Response $Response -Json '{"quoteResponse":{"result":[]}}'
    return
  }

  $spark = Get-SparkData -Symbols $symbols -Range "1d" -Interval "5m"
  $results = @()

  foreach ($entry in $spark.spark.result) {
    if (-not $entry.response -or $entry.response.Count -eq 0) { continue }

    $row = $entry.response[0]
    $meta = $row.meta
    $sourceClose = $row.close
    if ($null -eq $sourceClose -and $row.indicators -and $row.indicators.quote -and $row.indicators.quote.Count -gt 0) {
      $sourceClose = $row.indicators.quote[0].close
    }

    $closes = @()
    if ($sourceClose -is [System.Array]) {
      $closes = @(
        $sourceClose |
        ForEach-Object { if ($_ -is [System.Array]) { $_ } else { $_ } } |
        Where-Object { $_ -ne $null }
      )
    } elseif ($null -ne $sourceClose) {
      $closes = @($sourceClose)
    }
    $lastClose = $null
    if ($closes.Count -gt 0) {
      $lastClose = $closes[$closes.Count - 1]
    }

    $price = if ($meta.regularMarketPrice -ne $null) { $meta.regularMarketPrice } else { $lastClose }
    $prev = $meta.chartPreviousClose

    $chg = $null
    $chgPct = $null
    if ($price -ne $null -and $prev -ne $null -and [double]$prev -ne 0) {
      $chg = [double]$price - [double]$prev
      $chgPct = ($chg / [double]$prev) * 100
    }

    $results += [ordered]@{
      symbol = $meta.symbol
      shortName = $meta.shortName
      longName = $meta.longName
      currency = $meta.currency
      fullExchangeName = $meta.fullExchangeName
      exchange = $meta.exchangeName
      regularMarketPrice = $price
      regularMarketChange = $chg
      regularMarketChangePercent = $chgPct
      regularMarketPreviousClose = $prev
      regularMarketOpen = $prev
      regularMarketDayLow = $meta.regularMarketDayLow
      regularMarketDayHigh = $meta.regularMarketDayHigh
      marketCap = $null
      trailingPE = $null
    }
  }

  $payload = [ordered]@{ quoteResponse = [ordered]@{ result = $results } }
  Write-JsonResponse -Response $Response -Json ($payload | ConvertTo-Json -Depth 8)
}

function Handle-Chart {
  param($Request, $Response)

  $path = $Request.Url.AbsolutePath
  $symbol = $path.Substring("/api/chart/".Length)
  if ([string]::IsNullOrWhiteSpace($symbol)) {
    Write-JsonResponse -Response $Response -Json '{"chart":{"result":[]}}'
    return
  }

  $range = Get-QueryParam -Request $Request -Name "range" -Default "1mo"
  $interval = Get-QueryParam -Request $Request -Name "interval" -Default "1d"

  $spark = Get-SparkData -Symbols $symbol -Range $range -Interval $interval
  $entry = $spark.spark.result | Select-Object -First 1

  if (-not $entry -or -not $entry.response -or $entry.response.Count -eq 0) {
    Write-JsonResponse -Response $Response -Json '{"chart":{"result":[]}}'
    return
  }

  $row = $entry.response[0]

  $timestamps = @()
  if ($row.timestamp -is [System.Array]) {
    $timestamps = @(
      $row.timestamp |
      ForEach-Object { if ($_ -is [System.Array]) { $_ } else { $_ } } |
      Where-Object { $_ -ne $null }
    )
  } elseif ($null -ne $row.timestamp) {
    $timestamps = @($row.timestamp)
  }

  $sourceClose = $row.close
  if ($null -eq $sourceClose -and $row.indicators -and $row.indicators.quote -and $row.indicators.quote.Count -gt 0) {
    $sourceClose = $row.indicators.quote[0].close
  }

  $closeValues = @()
  if ($sourceClose -is [System.Array]) {
    $closeValues = @(
      $sourceClose |
      ForEach-Object { if ($_ -is [System.Array]) { $_ } else { $_ } } |
      Where-Object { $_ -ne $null }
    )
  } elseif ($null -ne $sourceClose) {
    $closeValues = @($sourceClose)
  }

  $payload = [ordered]@{
    chart = [ordered]@{
      result = @(
        [ordered]@{
          timestamp = $timestamps
          indicators = [ordered]@{
            quote = @(
              [ordered]@{ close = $closeValues }
            )
          }
        }
      )
    }
  }

  Write-JsonResponse -Response $Response -Json ($payload | ConvertTo-Json -Depth 10)
}

function Proxy-Yahoo {
  param($Request, $Response)

  try {
    $path = $Request.Url.AbsolutePath
    if ($path -eq "/api/quote") {
      Handle-Quote -Request $Request -Response $Response
    } elseif ($path.StartsWith("/api/chart/")) {
      Handle-Chart -Request $Request -Response $Response
    } else {
      Write-JsonResponse -Response $Response -Json '{"error":"Unknown API route"}' -StatusCode 404
    }
  } catch {
    $msg = $_.Exception.Message.Replace('"','\"')
    Write-JsonResponse -Response $Response -Json ("{`"error`":`"Yahoo proxy failed: $msg`"}") -StatusCode 502
  }
}

function Serve-Static {
  param($Request, $Response)

  $rawPath = $Request.Url.AbsolutePath
  $path = if ($rawPath -eq "/") { "/index.html" } else { $rawPath }
  $safe = $path.TrimStart('/').Replace('/', [IO.Path]::DirectorySeparatorChar)
  $full = Join-Path (Resolve-Path $WebRoot).Path $safe

  if (!(Test-Path $full -PathType Leaf)) {
    $Response.StatusCode = 404
    $bytes = [Text.Encoding]::UTF8.GetBytes("404 Not Found")
    $Response.ContentType = "text/plain; charset=utf-8"
    $Response.ContentLength64 = $bytes.Length
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.OutputStream.Close()
    return
  }

  $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
  $ct = if ($mime.ContainsKey($ext)) { $mime[$ext] } else { "application/octet-stream" }
  $bytes = [IO.File]::ReadAllBytes($full)

  $Response.StatusCode = 200
  $Response.ContentType = $ct
  $Response.ContentLength64 = $bytes.Length
  $Response.OutputStream.Write($bytes, 0, $bytes.Length)
  $Response.OutputStream.Close()
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Host "Server läuft auf http://localhost:$Port"

try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $req = $ctx.Request
    $res = $ctx.Response

    if ($req.Url.AbsolutePath.StartsWith("/api/")) {
      Proxy-Yahoo -Request $req -Response $res
    } else {
      Serve-Static -Request $req -Response $res
    }
  }
} finally {
  $listener.Stop()
  $listener.Close()
}
