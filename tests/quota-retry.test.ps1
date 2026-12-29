param([string]$TestRoot = [IO.Path]::GetTempPath())
$ErrorActionPreference = 'Stop'

function Assert-Retry {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw $Message }
}

$repo = Split-Path $PSScriptRoot -Parent
$script:AccountClientScript = Join-Path $repo 'pet\account-client.ps1'
. $script:AccountClientScript
$errors = $null
$tokens = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
  (Join-Path $repo 'pet\balance-pet.ps1'), [ref]$tokens, [ref]$errors)
Assert-Retry ($errors.Count -eq 0) 'Unable to parse the pet script.'
foreach ($name in 'Update-Balance', 'Set-AccountQueryFailure', 'Complete-BalanceQuery', 'Clear-AccountSnapshot', 'Sync-AccountSource',
    'Show-Bubble', 'Get-TalkLine', 'Get-RenderedBubble', 'Get-AccountDetailText', 'Show-LowQuotaNotice') {
  $definition = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
  . ([scriptblock]::Create($definition.Extent.Text))
}

# Keep the real asynchronous Node client. Substitute local fixture responses,
# a controllable timer, and disk-free status/log sinks.
function Get-ProviderConfig { Get-AccountClientConfig -AccountScript $script:AccountScript }
function Get-AlertThreshold { return $null }
function Write-PetStatus {}
function Write-BalanceLog {}
$balanceTimer = [pscustomobject]@{ Interval = 30000; Enabled = $false }
$balanceTimer | Add-Member ScriptMethod Start { $this.Enabled = $true }
$balanceTimer | Add-Member ScriptMethod Stop { $this.Enabled = $false }
$script:NormalRefreshMs = 30000
$script:State = @{ BalanceText = '—'; Bubble = ''; AccountDetailOpen = $false }
$fixtureRoot = Join-Path $TestRoot ('balance-pet-quota-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $fixtureRoot
$script:DataDir = $fixtureRoot
$noticeFile = Join-Path $fixtureRoot 'quota-notices.json'
$script:AccountScript = Join-Path $fixtureRoot 'fixture.mjs'
$responseFile = Join-Path $fixtureRoot 'fixture.json'
$runsFile = Join-Path $fixtureRoot 'runs.jsonl'
$releaseFile = Join-Path $fixtureRoot 'release-result'
$script:fixtureQueryCount = 0

function Set-FixtureResponse {
  param([string]$Source = 'account-a', [string]$ErrorText, [double]$PrimaryUsed = 20,
    [long]$PrimaryReset, [double]$SecondaryUsed = -1, [long]$SecondaryReset,
    [switch]$HoldResult, [switch]$SourceError, [switch]$DropResult, [string]$ResultSource)
  $response = @{
    source_id = $Source; kind = 'quota'; provider = 'fixture'; model = 'fixture'
    queried_at = '2026-11-19T15:03:24Z'
    data = @{rateLimits = @{planType = 'Plus'; primary = @{usedPercent = $PrimaryUsed; windowDurationMins = 300}}}
  }
  if ($PrimaryReset) { $response.data.rateLimits.primary.resetsAt = $PrimaryReset }
  if ($SecondaryUsed -ge 0) {
    $response.data.rateLimits.secondary = @{usedPercent = $SecondaryUsed; windowDurationMins = 10080}
    if ($SecondaryReset) { $response.data.rateLimits.secondary.resetsAt = $SecondaryReset }
  }
  if ($ErrorText) { $response.error = $ErrorText }
  [IO.File]::Delete($releaseFile)
  $fixture = @{
    query = $response
    holdResult = [bool]$HoldResult
    sourceError = [bool]$SourceError
    dropResult = [bool]$DropResult
    resultSource = $ResultSource
  }
  [IO.File]::WriteAllText($responseFile, ($fixture | ConvertTo-Json -Depth 8 -Compress))
}

function Wait-FixtureState {
  param([scriptblock]$Condition, [string]$Message)
  $clock = [Diagnostics.Stopwatch]::StartNew()
  while (-not (& $Condition)) {
    if ($clock.Elapsed.TotalSeconds -ge 10) { throw $Message }
    Complete-BalanceQuery
    Start-Sleep -Milliseconds 10
  }
}

function Finish-FixtureQuery {
  Assert-Retry ($null -ne $script:AccountTask) 'Expected an active query.'
  Wait-FixtureState { -not $script:AccountTask } 'Fixture query timed out.'
  Assert-Retry $balanceTimer.Enabled 'The next automatic refresh must be scheduled.'
  $script:fixtureQueryCount++
  $runs = @(Get-Content -LiteralPath $runsFile | ForEach-Object { $_ | ConvertFrom-Json })
  Assert-Retry ($runs.Count -eq $script:fixtureQueryCount) 'Each refresh must launch exactly one Node process.'
  Assert-Retry (-not @($runs | Where-Object mode -ne '--stream-json').Count) 'The pet must use the streaming invocation for every refresh.'
}

try {
  [IO.File]::WriteAllText($script:AccountScript, @'
import { appendFileSync, existsSync, readFileSync } from 'node:fs';
import { setTimeout } from 'node:timers/promises';
const mode = process.argv[2];
appendFileSync(new URL('runs.jsonl', import.meta.url), JSON.stringify({ pid: process.pid, mode }) + '\n');
if (mode !== '--stream-json') process.exit(64);
const { query, holdResult, sourceError, dropResult, resultSource } = JSON.parse(
  readFileSync(new URL('fixture.json', import.meta.url), 'utf8')
);
const send = (type, data) => process.stdout.write(JSON.stringify({ type, data }) + '\n');
const { source_id, kind, provider, model } = query;
if (!sourceError) send('source', { source_id, kind, provider, model });
if (holdResult) {
  const release = new URL('release-result', import.meta.url);
  const deadline = Date.now() + 10000;
  while (!existsSync(release)) {
    if (Date.now() >= deadline) process.exit(2);
    await setTimeout(20);
  }
}
if (dropResult) {
  process.exitCode = 1;
} else {
  if (resultSource) query.source_id = resultSource;
  send('result', sourceError ? { error: query.error } : query);
  if (query.error) process.exitCode = 1;
}
'@)
  Set-FixtureResponse
  Update-Balance
  Finish-FixtureQuery
  $lastGood = $script:State.QueriedAt
  Assert-Retry ($script:State.BalanceText -match '80%' -and $lastGood) 'Missing initial successful quota.'
  $script:Lines = @('余额还有 {b} 哦～')
  $script:LowLines = @('余额只剩 {b} 啦…')
  Show-Bubble -Text (Get-TalkLine)
  Assert-Retry ((Get-RenderedBubble) -match '80%') 'The greeting must show the current badge reading.'
  Set-FixtureResponse -PrimaryUsed 35
  Update-Balance -Manual
  Finish-FixtureQuery
  Assert-Retry ((Get-RenderedBubble) -match '65%') 'A greeting must use the refreshed value on the same account.'
  Set-FixtureResponse -Source 'account-b' -PrimaryUsed 42 -HoldResult
  Update-Balance -Manual
  Wait-FixtureState { $script:AccountTask.SourceId -eq 'account-b' } 'The new account was not identified.'
  Assert-Retry (-not $script:State.Bubble -and -not $script:State.HasAccountSnapshot) 'The prior account greeting must be removed on identification.'
  [IO.File]::WriteAllText($releaseFile, '')
  Finish-FixtureQuery
  Assert-Retry (-not (Get-RenderedBubble) -and $script:State.BalanceText -match '58%') 'The original greeting must not return after a switch.'
  Show-Bubble -Text '主人，要不要喝杯茶？'
  Set-FixtureResponse
  Update-Balance -Manual
  Finish-FixtureQuery
  Assert-Retry ((Get-RenderedBubble) -eq '主人，要不要喝杯茶？') 'Keep unrelated interactions on account switch.'

  Set-FixtureResponse -ErrorText 'offline'
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ((Get-RenderedBubble) -match '查询失败.*offline' -and $balanceTimer.Interval -eq 30000) 'First failure should appear once and retry after 30 seconds.'
  $script:State.Bubble = 'user interaction'
  foreach ($expected in 60000, 120000, 240000, 300000, 300000) {
    Set-FixtureResponse -ErrorText "offline $expected"
    Update-Balance
    Assert-Retry ((Get-RenderedBubble) -eq 'user interaction' -and -not $balanceTimer.Enabled) 'Automatic retries should be silent and run one at a time.'
    Finish-FixtureQuery
    Assert-Retry ($balanceTimer.Interval -eq $expected -and (Get-RenderedBubble) -eq 'user interaction') 'Retry delay or bubble changed unexpectedly.'
  }
  $script:State.AccountDetailOpen = $true
  Assert-Retry ((Get-RenderedBubble) -match '11-19 23:03' -and (Get-RenderedBubble) -match 'offline 300000' -and $script:State.QueriedAt -eq $lastGood) 'Details should retain the last good reading and latest error.'
  $script:State.AccountDetailOpen = $false
  Set-FixtureResponse
  Update-Balance -Manual
  Assert-Retry ($script:AccountTask -and (Get-RenderedBubble) -eq 'user interaction') 'Manual refresh should bypass backoff without covering speech.'
  $script:State.Bubble = ''
  Assert-Retry ((Get-RenderedBubble) -like '查询中*') 'Progress should be visible once the interaction ends.'
  Finish-FixtureQuery
  Assert-Retry (-not $script:State.LastError -and $balanceTimer.Interval -eq 30000) 'A successful reply must clear the failure and restore the usual interval.'

  Set-FixtureResponse -SourceError -ErrorText 'local identity lookup failed'
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.LastError -and $script:State.AccountSource -eq 'account-a' -and
      $script:State.QueriedAt -eq $lastGood -and $balanceTimer.Interval -eq 30000) 'A source-less error must retain the last verified account snapshot and schedule a retry.'
  Set-FixtureResponse -ResultSource 'unexpected-account' -PrimaryUsed 96
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.LastError -and $script:State.AccountSource -eq 'account-a' -and
      $script:State.BalanceText -match '80%' -and $balanceTimer.Interval -eq 60000) 'A successful payload for an unannounced account must never appear on the badge.'
  Set-FixtureResponse -DropResult
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.LastError -and $script:State.QueriedAt -eq $lastGood -and
      $balanceTimer.Interval -eq 120000) 'A worker that exits after announcing the same source must keep the old quota and continue backing off.'
  Set-FixtureResponse -HoldResult -PrimaryUsed 96
  Update-Balance
  Wait-FixtureState { $script:AccountTask.SourceId -eq 'account-a' } 'Timed fixture did not announce its account.'
  $timedProcessId = $script:AccountTask.Process.Id
  $script:AccountTask.Clock = @{ ElapsedMilliseconds = 17000 }
  Finish-FixtureQuery
  Wait-Process -Id $timedProcessId -Timeout 2 -ErrorAction SilentlyContinue
  Assert-Retry (-not (Get-Process -Id $timedProcessId -ErrorAction SilentlyContinue)) 'A timed-out worker remained alive.'
  Assert-Retry ($script:State.LastError -match '超时' -and -not $script:State.IsRefreshing -and
      $script:State.BalanceText -match '80%' -and $balanceTimer.Interval -eq 240000) 'A timeout must discard incomplete quota, clear query state, and continue backing off.'
  Set-FixtureResponse
  Update-Balance
  Finish-FixtureQuery

  Set-FixtureResponse -ErrorText 'second outage'
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ((Get-RenderedBubble) -match '查询失败.*second outage') 'A new outage must show one notice again.'
  Update-Balance
  $pending = $script:AccountTask
  Update-Balance -Manual
  Assert-Retry ([object]::ReferenceEquals($pending, $script:AccountTask) -and (Get-RenderedBubble) -like '查询中*') 'A manual refresh should share an in-flight retry.'
  Finish-FixtureQuery

  $script:State.Bubble = ''
  Set-FixtureResponse -Source 'account-b' -ErrorText 'new account offline' -HoldResult
  Update-Balance
  Wait-FixtureState { $script:State.AccountSource -eq 'account-b' } 'The confirmed account did not appear before the final result.'
  Assert-Retry ($script:AccountTask -and -not $script:State.QueriedAt -and $script:State.BalanceText -eq '—' -and
      -not $script:State.LastError -and -not $balanceTimer.Enabled -and (Get-RenderedBubble) -like '查询中*') 'The source message must clear the old account immediately and show visible refresh for the new account.'
  [IO.File]::WriteAllText($releaseFile, '')
  Finish-FixtureQuery
  Assert-Retry (-not $script:State.QueriedAt -and $script:State.BalanceText -eq '—' -and $script:State.Bubble -match 'new account offline' -and $balanceTimer.Interval -eq 30000) 'A new account needs its own snapshot and retry cycle.'

  $quotaNow = [DateTimeOffset]::FromUnixTimeSeconds([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
  $fiveHourReset = $quotaNow.AddMinutes(42)
  $weekReset = $quotaNow.AddDays(3).AddHours(4)
  $fiveHours = $fiveHourReset.ToUnixTimeSeconds()
  $week = $weekReset.ToUnixTimeSeconds()
  Set-FixtureResponse -Source 'fractional' -PrimaryUsed 90.1 -PrimaryReset $fiveHours -SecondaryUsed 99.5 -SecondaryReset $week
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.LowBalance -and $script:State.StatusColor -eq 'Low' -and
      $script:State.BalanceText -eq '额度 5h 9.9%｜周 0.5%' -and
      $script:State.Bubble -eq '额度快用完了：5h 9.9%｜周 0.5%') 'Fractional windows must preserve the badge and alert values.'
  $script:State.Bubble = ''
  Set-FixtureResponse -Source 'fractional' -PrimaryUsed 90.001 -PrimaryReset $fiveHours -SecondaryUsed 99.999 -SecondaryReset $week
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.LowBalance -and $script:State.BalanceText -eq '额度 5h <10%｜周 <0.01%' -and
      -not $script:State.Bubble) 'Formatting cannot mask a threshold crossing or repeat an existing notice.'

  Set-FixtureResponse -PrimaryUsed 90 -PrimaryReset $fiveHours -SecondaryUsed 90 -SecondaryReset $week
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry (-not $script:State.LowBalance -and $script:State.Bubble -notlike '额度快用完了：*') 'Exactly ten percent should not alert.'

  Set-FixtureResponse -PrimaryUsed 92 -PrimaryReset $fiveHours -SecondaryUsed 93 -SecondaryReset $week
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.StatusColor -eq 'Low' -and $script:State.Bubble -eq '额度快用完了：5h 8%｜周 7%') 'Two low windows must share one alert.'
  Assert-Retry (Test-Path -LiteralPath $noticeFile) 'The alert record must survive a desktop restart.'
  $script:State.AccountDetailOpen = $true
  $detail = Get-RenderedBubble -Now $quotaNow.UtcDateTime
  Assert-Retry ($detail -match '约 42 分钟后重置' -and $detail -match '约 3天4小时后重置' -and $detail -match '北京时间') 'The existing details should show both reset countdowns.'
  $detail = Get-AccountDetailText -Now $fiveHourReset.AddSeconds(-15)
  Assert-Retry ($detail -match '1 分钟内重置') 'An imminent reset should show under a minute.'
  $detail = Get-AccountDetailText -Now $fiveHourReset.AddSeconds(1)
  Assert-Retry ($detail -match '重置时间已到，等待新数据' -and $detail -match '8%') 'Passing a reset time must expire the countdown without refreshing the prior percentage.'
  $script:State.AccountDetailOpen = $false
  $script:State.Bubble = ''
  $script:State.QuotaNotices = $null
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry (-not $script:State.Bubble) 'Reloading the alert record must not repeat a notice for the same windows.'

  Set-FixtureResponse -PrimaryUsed 92 -PrimaryReset ($fiveHours + 30) -SecondaryUsed 93 -SecondaryReset $week
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry (-not $script:State.Bubble) 'A small reset timestamp adjustment cannot repeat a warning for an active window.'

  # Advance the notification clock past the end of the original window.
  # A genuinely new reset window can alert again, but leave existing UI alone.
  $afterReset = $fiveHourReset.AddSeconds(5)
  Set-FixtureResponse -PrimaryUsed 94 -PrimaryReset ($fiveHours + 18000) -SecondaryUsed 93 -SecondaryReset $week
  $script:State.TaskWaiting = $true
  Update-Balance
  Finish-FixtureQuery
  Show-LowQuotaNotice -Now $afterReset
  Assert-Retry (-not $script:State.Bubble) 'Do not replace the prompt while waiting for an answer.'
  $script:State.TaskWaiting = $false
  $script:State.AccountDetailOpen = $true
  Show-LowQuotaNotice -Now $afterReset
  Assert-Retry ($script:State.AccountDetailOpen -and -not $script:State.Bubble) 'Do not replace open quota details.'
  $script:State.AccountDetailOpen = $false
  Show-LowQuotaNotice -Now $afterReset
  Assert-Retry ($script:State.Bubble -eq '额度快用完了：5h 6%') 'Only a genuinely new reset window should alert once the view is free.'
  $script:State.AccountDetailOpen = $true
  Assert-Retry ((Get-RenderedBubble) -match '5h 剩余 6%') 'A fresh reading should invalidate the cached details.'
  $script:State.AccountDetailOpen = $false

  Set-FixtureResponse -ErrorText '账号已切换' -ResultSource 'account-b'
  Update-Balance
  Finish-FixtureQuery
  Assert-Retry ($script:State.AccountSource -eq 'account-b' -and -not $script:State.QueriedAt -and
      $script:State.BalanceText -eq '—' -and $balanceTimer.Interval -eq 30000) 'A confirmed account change during an in-flight request must discard the old result and clear the display.'
  $noticeRecord = [IO.File]::ReadAllText($noticeFile)
  Assert-Retry (-not $noticeRecord.Contains('account-a') -and -not $noticeRecord.Contains('account-b')) 'The notice file should contain opaque keys only.'
  $script:AccountScript = Join-Path $fixtureRoot 'missing-module.mjs'
  $script:State.Bubble = ''
  Update-Balance
  Assert-Retry ($script:State.LastError -match '无法识别' -and $balanceTimer.Enabled -and $balanceTimer.Interval -eq 60000 -and -not $script:State.Bubble) 'Local lookup failures must use the same retry path.'
  $script:NormalRefreshMs = [int]::MaxValue
  $balanceTimer.Interval = [int]::MaxValue
  Update-Balance
  Assert-Retry ($balanceTimer.Interval -eq [int]::MaxValue) 'Long user-defined intervals must remain valid without overflow.'
  'Quota retry tests passed.'
} finally {
  if ($script:AccountTask) { Close-AccountClientProcess -Process $script:AccountTask.Process }
  foreach ($file in $responseFile, $runsFile, $releaseFile, $noticeFile, (Join-Path $fixtureRoot 'fixture.mjs')) {
    if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
  }
  [IO.Directory]::Delete($fixtureRoot)
}
