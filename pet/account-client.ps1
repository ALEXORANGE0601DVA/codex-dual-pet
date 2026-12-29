# Shared with the headless check and background GUI query. Credentials remain in Node.
function Get-AccountClientConfig {
  param([string]$AccountScript)
  if (-not (Test-Path -LiteralPath $AccountScript)) { throw '找不到账户查询模块' }
  $candidates = @()
  if ($env:CODEX_MCP_NODE_PATH) { $candidates += $env:CODEX_MCP_NODE_PATH }
  if ($env:USERPROFILE) {
    $candidates += (Join-Path $env:USERPROFILE '.cache\codex-runtimes\codex-primary-runtime\dependencies\node\bin\node.exe')
  }
  $candidates += (Get-Command node -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) {
      return @{ Node = $candidate; AccountScript = $AccountScript }
    }
  }
  throw '找不到账户查询所需的 Node 运行时'
}

# Node is short-lived. Keep only the path in this process and let each query
# read its own account. Recheck updates even if the previous version remains.
$script:AccountCliCache = $null
function Get-AccountDesktopCli {
  param([string]$LocalAppData)
  $base = if ($LocalAppData -and [IO.Path]::IsPathFullyQualified($LocalAppData)) {
    [IO.Path]::Combine($LocalAppData, 'OpenAI', 'Codex', 'bin')
  }
  $stamp = if ($base) { [IO.Directory]::GetLastWriteTimeUtc($base) }
  $cached = $script:AccountCliCache
  if ($cached -and $cached.Base -eq $base -and $cached.Stamp -eq $stamp -and
      $cached.Expires -gt [datetime]::UtcNow) {
    $file = [IO.FileInfo]::new($cached.Path)
    if ($file.Exists -and $file.Length -gt 0) { return $cached.Path }
  }
  $script:AccountCliCache = $null
  $latest = $null
  if ($base -and [IO.Directory]::Exists($base)) {
    foreach ($directory in [IO.Directory]::EnumerateDirectories($base)) {
      $file = [IO.FileInfo]::new([IO.Path]::Combine($directory, 'codex.exe'))
      if ($file.Exists -and $file.Length -gt 0 -and
          (-not $latest -or $file.LastWriteTimeUtc -gt $latest.LastWriteTimeUtc)) { $latest = $file }
    }
  }
  if (-not $latest) {
    # Other desktop builds keep a running CLI in resources. Don't treat
    # the Electron application (also named Codex.exe) as an app-server.
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    foreach ($process in @(Get-Process -Name codex -ErrorAction SilentlyContinue)) {
      try {
        if ($process.SessionId -ne $sessionId) { continue }
        $path = $process.Path
        if ($path -notmatch '[\\/](?:bin[\\/](?:[^\\/]+[\\/])?|resources[\\/])codex\.exe$') { continue }
        $file = [IO.FileInfo]::new($path)
        if ($file.Exists -and $file.Length -gt 0 -and
            (-not $latest -or $file.LastWriteTimeUtc -gt $latest.LastWriteTimeUtc)) { $latest = $file }
      } catch { continue }
    }
  }
  if ($latest) {
    $script:AccountCliCache = @{
      Base = $base; Stamp = $stamp; Path = $latest.FullName; Expires = [datetime]::UtcNow.AddMinutes(5)
    }
    return $latest.FullName
  }
}

function Set-AccountClientCli {
  param([Diagnostics.ProcessStartInfo]$StartInfo)
  $variables = $StartInfo.Environment
  # Never overwrite a valid explicit override or modify the parent environment.
  foreach ($name in 'BALANCE_CODEX_PATH','CODEX_CLI_PATH','CODEX_EXECUTABLE_PATH') {
    $path = $variables[$name]
    if (-not $path) { continue }
    if ([IO.Path]::IsPathFullyQualified($path)) {
      $file = [IO.FileInfo]::new($path)
      if ($file.Exists -and $file.Length -gt 0 -and
          $file.FullName -notmatch '[\\/](?:ChatGPT\.exe|(?:app|OpenAI\.Codex[^\\/]*)[\\/]codex\.exe)$') { return }
    }
    $null = $variables.Remove($name)
  }
  $cli = Get-AccountDesktopCli -LocalAppData $variables['LOCALAPPDATA']
  if ($cli) { $variables['BALANCE_CODEX_PATH'] = $cli }
  $variables['BALANCE_PET_CLI_PROBED'] = '1'
}

function Start-AccountClientProcess {
  param([hashtable]$Config, [string]$Mode)
  $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
  $startInfo.FileName = $Config.Node
  $startInfo.ArgumentList.Add($Config.AccountScript)
  $startInfo.ArgumentList.Add($Mode)
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true
  $startInfo.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
  $startInfo.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
  # A plugin launcher can pass a minimal environment without the OS variable.
  if ([OperatingSystem]::IsWindows() -and $Mode -ne '--source-json') {
    try { Set-AccountClientCli -StartInfo $startInfo } catch { } # Node can still discover the CLI.
  }
  $process = [System.Diagnostics.Process]::new()
  $process.StartInfo = $startInfo
  try {
    if (-not $process.Start()) { throw '账户查询进程未能启动' }
    return $process
  } catch {
    $process.Dispose()
    throw
  }
}

function Close-AccountClientProcess {
  param([Diagnostics.Process]$Process)
  try { if (-not $Process.HasExited) { $Process.Kill($true) } } catch { }
  try { $Process.StandardOutput.Dispose() } catch { }
  try { $Process.StandardError.Dispose() } catch { }
  $Process.Dispose()
}

function Start-AccountClientQuery {
  param([hashtable]$Config)
  $process = Start-AccountClientProcess -Config $Config -Mode '--stream-json'
  try {
    # Drain diagnostics without retaining or displaying them.
    $null = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    return @{
      Process = $process
      Clock = [Diagnostics.Stopwatch]::StartNew()
      Read = $process.StandardOutput.ReadLineAsync()
      SourceId = $null
      Result = $null
    }
  } catch {
    Close-AccountClientProcess -Process $process
    throw
  }
}

function Read-AccountClientMessage {
  param([hashtable]$Query)
  if ($Query.Read -and $Query.Read.IsCompleted) {
    try { $line = $Query.Read.GetAwaiter().GetResult() } catch { throw '无法读取账户查询结果' }
    if ($null -ne $line) {
      try { $message = ConvertFrom-Json -InputObject $line -NoEnumerate -ErrorAction Stop }
      catch { throw '账户查询模块未返回有效结果' }
      if ($message -isnot [pscustomobject] -or $message.type -isnot [string] -or
          $message.type -cnotin @('source', 'result') -or $message.data -isnot [pscustomobject]) {
        throw '账户查询模块未返回有效结果'
      }
      $Query.Read = $Query.Process.StandardOutput.ReadLineAsync()
      return $message
    }
    $Query.Read = $null
  }
  if (-not $Query.Read -and $Query.Process.HasExited) {
    return @{ type = 'complete'; ExitCode = $Query.Process.ExitCode }
  }
  if ($Query.Clock.ElapsedMilliseconds -ge 17000) { throw '账户查询超时，请检查服务商连接' }
}

function Invoke-AccountClient {
  param([hashtable]$Config, [switch]$SourceOnly)
  $mode = if ($SourceOnly) { '--source-json' } else { '--json' }
  $process = Start-AccountClientProcess -Config $Config -Mode $mode
  try {
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    if (-not $process.WaitForExit(17000)) {
      throw '账户查询超时，请检查服务商连接'
    }
    $output = $stdoutTask.GetAwaiter().GetResult().Trim()
    # Never expose stderr: third-party errors may contain credentials or identity.
    $null = $stderrTask.GetAwaiter().GetResult()
    try { $result = $output | ConvertFrom-Json -ErrorAction Stop }
    catch { throw '账户查询模块未返回有效结果' }
    if (-not $result) { throw '账户查询模块返回空结果' }
    if ($process.ExitCode -ne 0 -and -not $result.error) { throw '账户查询失败' }
    return $result
  } finally {
    Close-AccountClientProcess -Process $process
  }
}

function Get-QuotaWindowLabel {
  param([int]$Minutes)
  if ($Minutes -eq 10080) { return '周' }
  if ($Minutes -ge 60 -and $Minutes % 60 -eq 0) { return (($Minutes / 60).ToString() + 'h') }
  if ($Minutes -gt 0) { return ($Minutes.ToString() + 'm') }
  return '额度'
}

function Format-QuotaResetCountdown {
  param([datetimeoffset]$ResetAt, [datetimeoffset]$Now)
  $minutes = [long][Math]::Ceiling(($ResetAt - $Now).TotalMinutes)
  if ($minutes -le 0) { return '重置时间已到，等待新数据' }
  if ($minutes -eq 1) { return '1 分钟内重置' }
  if ($minutes -lt 60) { return "约 $minutes 分钟后重置" }
  if ($minutes -lt 1440) {
    $hours = [long][Math]::Floor($minutes / 60)
    $remainder = $minutes % 60
    if ($remainder -eq 0) { return "约 $hours 小时后重置" }
    return "约 ${hours}小时${remainder}分钟后重置"
  }
  $days = [long][Math]::Floor($minutes / 1440)
  $hours = [long][Math]::Floor(($minutes % 1440) / 60)
  if ($hours -eq 0) { return "约 $days 天后重置" }
  return "约 ${days}天${hours}小时后重置"
}

function ConvertTo-AccountDisplay {
  param($Query, $Alert)
  if ($Query.error) { throw [string]$Query.error }
  if ($Query.kind -eq 'quota') {
    $data = $Query.data
    $limits = $null
    if ($data.rateLimitsByLimitId) {
      # Use the Codex bucket, not an unrelated model-specific bucket.
      $limits = $data.rateLimitsByLimitId.codex
    }
    if (-not $limits) { $limits = $data.rateLimits }
    if (-not $limits) { throw '账户未返回可用额度' }
    $parts = @()
    $plan = ('ChatGPT ' + [string]$limits.planType).Trim()
    $details = @($plan)
    $windows = @()
    $chinaZone = [TimeZoneInfo]::FindSystemTimeZoneById('China Standard Time')
    $low = $false
    foreach ($slot in 'primary', 'secondary') {
      $window = $limits.$slot
      if ($null -eq $window -or $null -eq $window.usedPercent) { continue }
      # Keep the decimal percentage through threshold checks and notification deduplication.
      $remaining = [Math]::Clamp(100d - [decimal]$window.usedPercent, 0d, 100d)
      $duration = [int]$window.windowDurationMins
      $label = Get-QuotaWindowLabel -Minutes $duration
      $percentage = '{0:0.##}%' -f $remaining
      # Avoid rounding a positive balance to zero or a low one up to the threshold.
      if ($remaining -gt 0 -and $remaining -lt 0.005d) { $percentage = '<0.01%' }
      elseif ($remaining -ge 9.995d -and $remaining -lt 10) { $percentage = '<10%' }
      $parts += "$label $percentage"
      if ($remaining -lt 10) { $low = $true }
      $resetAt = $null
      $resetLabel = ''
      if ($window.resetsAt -gt 0) {
        try {
          $resetAt = [DateTimeOffset]::FromUnixTimeSeconds([long]$window.resetsAt)
          $resetLabel = [TimeZoneInfo]::ConvertTime($resetAt, $chinaZone).ToString('MM-dd HH:mm')
        } catch { $resetAt = $null }
      }
      $reset = if ($resetLabel) { "$resetLabel 重置" } else { '重置时间未知' }
      $details += "$label 剩余 $percentage，$reset"
      $windows += @{
        Key = "$slot/${duration}"; Label = $label; Percent = $remaining; PercentText = $percentage
        ResetAt = $resetAt; ResetLabel = $resetLabel
      }
    }
    if ($parts.Count -eq 0) { throw '账户额度暂不可用' }
    return @{
      Text = '额度 ' + ($parts -join '｜'); Low = $low; Kind = 'quota'
      Value = $null; Currency = $null; Provider = $Query.provider
      Source = $Query.source_id; Model = $Query.model; QueriedAt = $Query.queried_at
      Detail = ($details -join '；')
      QuotaPlan = $plan; QuotaWindows = $windows
    }
  }
  if ($Query.kind -ne 'balance') { throw '当前服务商没有可查询的余额接口' }
  $data = $Query.data
  $infos = @($data.balance_infos)
  $primary = $infos | Where-Object { $_.currency -eq 'CNY' } | Select-Object -First 1
  if (-not $primary) { $primary = $infos | Where-Object { $_.currency -eq 'USD' } | Select-Object -First 1 }
  if (-not $primary) { $primary = $infos | Where-Object { $_.currency -and $null -ne $_.total_balance } | Select-Object -First 1 }
  if (-not $primary -or $null -eq $primary.total_balance) { throw '接口未返回余额明细' }
  $value = 0.0
  if (-not [double]::TryParse([string]$primary.total_balance, [Globalization.NumberStyles]::Float,
    [Globalization.CultureInfo]::InvariantCulture, [ref]$value)) { throw '接口返回的余额无效' }
  $symbol = switch ($primary.currency) { 'CNY' { '¥' } 'USD' { '$' } default { [string]$primary.currency + ' ' } }
  $low = ($data.is_available -eq $false)
  if ($Alert -and $Alert.Currency -eq $primary.currency) { $low = $low -or ($value -lt $Alert.Threshold) }
  return @{
    Text = $symbol + [string]$primary.total_balance; Low = $low; Kind = 'balance'
    Value = $value; Currency = $primary.currency; Provider = $Query.provider
    Source = $Query.source_id; Model = $Query.model; QueriedAt = $Query.queried_at
    Detail = ([string]$Query.provider + ' 余额 ' + $symbol + [string]$primary.total_balance)
  }
}
