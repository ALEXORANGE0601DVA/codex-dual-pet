param([string]$ModulePath = (Join-Path $PSScriptRoot '..\pet\usage-reader.ps1'))
$ErrorActionPreference = 'Stop'
. $ModulePath

function Assert-Usage($Actual, $Expected, [string]$Message) {
  if ($Actual -ne $Expected) { throw "$Message (expected $Expected, got $Actual)" }
}
function New-Delta([string]$Id, [int]$Tokens) {
  $item = @{ type = 'event_msg'; timestamp = '2026-01-01T01:00:00Z'
    payload = @{type='token_usage_record'; request_id=$Id; usage=@{output_tokens=$Tokens}} }
  return ($item | ConvertTo-Json -Depth 6 -Compress) + "`r`n"
}
function New-Total([int]$Tokens) {
  return '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":' + $Tokens + '}}}}' + "`n"
}
function Select-Fixture([string]$Path, [int]$Size = 4194304) {
  Update-UsageStats -RolloutFiles @([IO.FileInfo]::new($Path)) -MaxBytes $Size
}
function Wait-ForUsage([int]$Size) {
  while ($script:Usage.Backlog) {
    $offset = $script:Usage.Offset
    Continue-UsageRead -MaxBytes $Size
    if ($script:Usage.Offset -le $offset -or $script:Usage.Offset -gt $offset + $Size) { throw 'Invalid read budget' }
  }
}

# Exercise the actual badge and detail calculations under a fixed local clock.
# Avoid running any desktop startup code, account lookups or polling.
function Test-UsageClock {
  $errors=$null; $tokens=$null
  $source = Join-Path (Split-Path $ModulePath -Parent) 'balance-pet.ps1'
  $ast = [Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
  if ($errors.Count) { throw $errors[0] }
  foreach ($name in 'Format-Count','Get-HourlyCost','Get-UsageRateText','Update-StatsText','Get-UsageDetail') {
    $fn = $ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
  }
  $script:State = @{ AccountKind='quota' }
  $instant = [DateTimeOffset]::Parse('2026-03-18T05:06:07.1234567Z')
  function Get-Date { $fixtureClock.LocalDateTime }
  foreach ($stamp in '2026-03-18T05:06:07.1234567Z','2026-03-18T13:06:07.1234567+08:00','2026-03-18T02:06:07.1234567-03:00') {
    Reset-UsageReader
    $fixtureClock = $instant.AddSeconds(5)
    Read-UsageEvent -Line ('{"type":"event_msg","timestamp":"' + $stamp + '","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":120}}}}')
    Assert-Usage $script:Usage.Recent[0].t.Ticks $instant.LocalDateTime.Ticks 'Time zone or fractional seconds were lost'
    Update-StatsText
    Assert-Usage ($script:State.StatsText.EndsWith('｜2 tok/s')) $true 'The badge should count the last minute'
    Assert-Usage ((Get-UsageDetail).EndsWith(' 2 tok/s')) $true 'The detail should match the badge'
    $fixtureClock = $instant.AddSeconds(60).AddMilliseconds(1)
    Update-StatsText
    Assert-Usage ($script:State.StatsText.EndsWith('｜0 tok/s')) $true 'A reading older than 60 seconds must leave the speed window'
    Assert-Usage $script:Usage.Output 120 'Expiring a speed sample must not change the cumulative total'
  }
  foreach ($count in 1,6) {
    Reset-UsageReader
    $fixtureClock = $instant.AddMilliseconds(-1)
    Read-UsageEvent -Line ('{"type":"event_msg","timestamp":"2026-03-18T05:06:07.1234567Z","payload":{"type":"token_usage_record","usage":{"output_tokens":' + $count + '}}}')
    Assert-Usage (Get-UsageRateText) '0' 'A future sample should wait until its timestamp'
    $fixtureClock = $instant.AddSeconds(5)
    Update-StatsText
    $expected = '{0:0.##} tok/s' -f ($count / 60.0)
    Assert-Usage ($script:State.StatsText.EndsWith('｜' + $expected)) $true 'Small nonzero speeds should be visible'
    Assert-Usage ((Get-UsageDetail).EndsWith(' ' + $expected)) $true 'Detail should retain the same fractional speed'
  }
  Reset-UsageReader
  foreach ($stamp in '2026-03-18T05:06:07.123Z','2026-03-18T05:06:07.678Z','2026-03-18T05:06:07.678Z') {
    Read-UsageEvent -Line ('{"type":"event_msg","timestamp":"' + $stamp + '","payload":{"type":"token_usage_record","usage":{"output_tokens":5}}}')
  }
  Assert-Usage $script:Usage.Output 10 'Legacy events without IDs must retain subsecond identity'
  Assert-Usage $script:Usage.Requests 2 'Only the exact duplicate should be discarded'
  Reset-UsageReader
}
Test-UsageClock

$script:SessionsDir = Join-Path ([IO.Path]::GetTempPath()) ('usage-cache-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($script:SessionsDir)
$a,$b,$c,$d = foreach ($id in 'A','B','C','D') { Join-Path $script:SessionsDir "$id.jsonl" }
$header = '{"type":"session_meta","payload":{"source":"desktop"}}' + "`n"
try {
  $first = New-Delta '一条🐳' 13
  [IO.File]::WriteAllText($a, $header + $first + $first)
  [IO.File]::WriteAllText($b, $header + (New-Total 4))
  [IO.File]::WriteAllText($c, $header + (New-Delta 'C' 6))
  [IO.File]::WriteAllText($d, $header + (New-Delta 'D' 8))
  Select-Fixture $a 1
  Assert-Usage $script:Usage.Backlog $true 'Small batch exposes backlog'
  Wait-ForUsage 1
  Assert-Usage $script:Usage.Output 13 'Split token markers and UTF-8 work at every byte boundary'
  Assert-Usage $script:Usage.Requests 1 'Duplicate legacy event skipped'
  Select-Fixture $b
  Assert-Usage $script:Usage.Output 4 'Independent cumulative counters'
  $oldOffset = $script:UsageHistory[$a].Offset
  [IO.File]::AppendAllText($a, $first + (New-Delta '一条🐟' 13))
  Select-Fixture $a 1
  Assert-Usage $script:Usage.Offset ($oldOffset + 1) 'Switch resumes the saved offset'
  Wait-ForUsage 7
  Assert-Usage $script:Usage.Output 26 'Deduplication preserved after resuming'
  Assert-Usage $script:Usage.Requests 2 'Distinct multibyte IDs preserved'
  Select-Fixture $c
  Select-Fixture $d
  Assert-Usage $script:UsageHistory.Count 2 'Only two inactive snapshots'
  Assert-Usage $script:UsageHistory.Contains($b) $false 'Least recently used snapshot evicted'
  Select-Fixture $b 2
  Assert-Usage $script:Usage.Offset 2 'Evicted snapshot restarts'
  Wait-ForUsage 3
  Assert-Usage $script:Usage.Output 4 'Eviction leaves totals unchanged'

  [IO.File]::WriteAllText($b, $header)
  Select-Fixture $b
  Assert-Usage $script:Usage.Output 0 'Truncated session resets'
  [IO.File]::AppendAllText($b, (New-Total 5))
  Select-Fixture $b
  Select-Fixture $c
  $stamp = [IO.File]::GetLastWriteTimeUtc($b)
  [IO.File]::WriteAllText($b, $header + (New-Total 2))
  [IO.File]::SetLastWriteTimeUtc($b, $stamp)
  Select-Fixture $b
  Assert-Usage $script:Usage.Output 2 'Same-size replacement with preserved timestamps'
  [IO.File]::WriteAllText($b, $header + (New-Total 1) + (' ' * 1000) + "`n")
  Select-Fixture $b
  Assert-Usage $script:Usage.Output 1 'Truncation and regrowth between polls'

  $hold = [IO.File]::Open($b, 'Open', 'Read', 'None')
  try {
    Select-Fixture $b
    Assert-Usage $script:Usage.Output 1 'Sharing violation preserves totals'
  } finally { $hold.Dispose() }
  Update-UsageStats -RolloutFiles @()
  Assert-Usage $script:Usage.Output 1 'Failed directory scan preserves totals'
  [IO.File]::Delete($b)
  Update-UsageStats -RolloutFiles @()
  Assert-Usage $script:Usage.Output 0 'Verified deletion drops stale totals'

  Select-Fixture $c
  [IO.File]::WriteAllText($c, '{"type":"session_meta","payload":{"source":"subagent"}}' + "`n" + (New-Total 13) + (' ' * 2000))
  Select-Fixture $c
  Assert-Usage $script:Usage.Output 0 'Replacement with a child is excluded'

  [IO.File]::WriteAllText($a, $header + '{"type":"response_item","example":"token_count","body":"' + ('x' * 2097152))
  Select-Fixture $a 131072
  Wait-ForUsage 131072
  Assert-Usage ($script:Usage.Carry.Length -le 20) $true 'Long partial line has bounded carry'
  Select-Fixture $d
  [IO.File]::AppendAllText($a, '"}' + "`n" + (New-Total 8) + (New-Total 7) + (New-Total 10))
  $before = [GC]::GetAllocatedBytesForCurrentThread()
  Select-Fixture $a 15
  $allocated = [GC]::GetAllocatedBytesForCurrentThread() - $before
  Assert-Usage ($allocated -lt 2MB) $true 'A marker inside a large tool response caused a full-line allocation'
  Wait-ForUsage 17
  Assert-Usage $script:Usage.Output 10 'Incomplete non-event and stale totals ignored'
  Assert-Usage $script:Usage.Requests 2 'Only two cumulative increases'
  for ($i = 0; $i -le 4096; $i++) { [void]$script:Usage.SeenEvents.Add("synthetic-$i") }
  Select-Fixture $d
  Assert-Usage $script:UsageHistory.Contains($a) $false 'Large deduplication sets are not retained'
  # Yield in the middle of densely packed events. Include multibyte IDs so a
  # character count used as a byte position would corrupt the next record.
  $dense = [Text.StringBuilder]::new($header)
  for ($i = 1; $i -le 500; $i++) {
    [void]$dense.Append((New-Delta ("鲸鱼-"+$i) 1))
  }
  [IO.File]::WriteAllText($a,$dense.ToString())
  Update-UsageStats -RolloutFiles @([IO.FileInfo]::new($a)) -MaxBytes 131072 -BudgetMs 1
  Wait-ForUsage 131072
  Assert-Usage $script:Usage.Requests 500 'Yielding in the middle of a batch preserves each complete event'
  Assert-Usage $script:Usage.Output 500 'Dense token records are counted once'
  Assert-Usage $script:Usage.Offset ([IO.FileInfo]::new($a).Length) 'Resume used an invalid byte offset'
  # The large-line filter must not impose a size limit on real token events.
  $large = '{"type":"event_msg","payload":{"type":"token_usage_record","request_id":"large","extra":"' + ('x' * 1100000) + '","usage":{"output_tokens":7}}}'
  [IO.File]::WriteAllText($a, $header + $large + [char]10)
  Select-Fixture $a 131072
  Wait-ForUsage 131072
  Assert-Usage $script:Usage.Output 7 'A real long usage event was dropped'
  'PASS: UTC and offset times, subsecond identity, large event filtering, bounded usage cache, incremental reads, split UTF-8, deduplication, deletion, replacement and sharing violations'
} finally {
  foreach ($file in $a,$b,$c,$d) { [IO.File]::Delete($file) }
  [IO.Directory]::Delete($script:SessionsDir)
}
