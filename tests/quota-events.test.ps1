# Synthetic observations, clock and CSV. Never start the GUI or query an account.
param([string]$TestRoot=[IO.Path]::GetTempPath())
$ErrorActionPreference='Stop'
$path = Join-Path (Split-Path $PSScriptRoot -Parent) 'pet\balance-pet.ps1'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw $errors[0] }
foreach ($name in 'Show-LowQuotaNotice','Write-BalanceLog','Get-HourlyCost') {
  $def = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name}, $true)
  . ([scriptblock]::Create($def.Extent.Text))
}
function Assert-Event($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Show-Bubble { param($Text,$Seconds,$Expression) $script:Alert = $Text }
function Show-SmartLook { param($Id) $script:Look = $Id }
function Get-Date { $script:Clock.DateTime }
function Set-Reading([decimal]$Primary, $Reset, [decimal]$Week=-1) {
  $script:Alert = $script:Look = ''
  $script:State.LowBalance = $Primary -lt 10 -or ($Week -ge 0 -and $Week -lt 10)
  $script:State.QuotaWindows = @(
    @{ Key='primary/300'; Label='5h'; Percent=$Primary; PercentText="$Primary%"; ResetAt=$Reset }
  )
  if ($Week -ge 0) {
    $script:State.QuotaWindows += @{ Key='secondary/10080'; Label='周'; Percent=$Week; PercentText="$Week%"; ResetAt=$script:WeekEnd }
  }
  Show-LowQuotaNotice -Now $script:Clock
}
$script:DataDir = Join-Path $TestRoot ('pet-quota-events-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($script:DataDir)
$noticeFile = Join-Path $script:DataDir 'quota-notices.json'
$script:BalanceLogFile = Join-Path $script:DataDir 'balance-log.csv'
$script:Clock = [DateTimeOffset]::Parse('2026-07-10T11:00:00Z')
$script:WeekEnd = $script:Clock.AddDays(4)
$script:State = @{ AccountKind='quota'; AccountSource='alpha'; NotifyRecovery=$true; SmartLooks=$false }
$script:Dragon = @{ Mode='idle' }
$script:Drag = @{ Active=$false }
try {
  # A low from an older version may have no reset on the next successful response.
  $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('alpha|primary/300')))
  $reset = $script:Clock.AddHours(1)
  [IO.File]::WriteAllText($noticeFile, (@{ $key=$reset.ToUnixTimeSeconds() } | ConvertTo-Json))
  Set-Reading 8 $reset
  Assert-Event (-not $script:Alert) 'Legacy low duplicated after upgrading'
  $script:Clock = $reset.AddMinutes(1)
  $script:State.LastError = 'offline'
  Set-Reading 100 $null
  Assert-Event (-not $script:Alert) 'Failure inferred recovery from the clock'
  $script:State.LastError = $null
  $script:State.AccountSource = 'beta'
  Set-Reading 100 $null
  Assert-Event (-not $script:Alert) 'Another account inherited a recovery'
  $script:State.AccountSource = 'alpha'
  $script:State.FullscreenHidden = $true
  Set-Reading 100 $null
  Assert-Event (-not $script:Alert) 'Recovery interrupted a fullscreen app'
  $script:State.QuotaNotices = $null
  $script:State.FullscreenHidden = $false
  $script:State.UsageDetailOpen = $true
  Set-Reading 50 $null
  Assert-Event (-not $script:Alert) 'Recovery replaced usage details'
  $script:State.UsageDetailOpen = $false
  Set-Reading 44 $null
  Assert-Event ($script:Alert -eq '额度已恢复 · 5h 44%' -and -not $script:Look) 'Expected recovery with the latest value'
  $script:State.QuotaNotices = $null
  Set-Reading 30 $null
  Assert-Event (-not $script:Alert) 'Recovery repeated after restart'
  $script:State.FullscreenHidden = $true
  Set-Reading 9 $null
  Assert-Event (-not $script:Alert) 'Low interrupted a fullscreen app'
  $script:State.FullscreenHidden = $false
  Set-Reading 9 $null
  Assert-Event ($script:Alert -eq '额度快用完了：5h 9%') 'Expired cycle blocked a new low without a reset'
  Set-Reading 8 $null
  Assert-Event (-not $script:Alert) 'Low with missing reset repeated'
  $script:State.NotifyRecovery = $false
  $script:State.SmartLooks = $true
  Set-Reading 10 $null
  Assert-Event (-not $script:Alert -and $script:Look -eq 'star') 'Smart recovery must be independent of the bubble setting'
  $script:State.NotifyRecovery = $true
  Set-Reading 11 $null
  Assert-Event (-not $script:Alert -and -not $script:Look) 'Enabled notifications replayed an old recovery'

  $next = $script:Clock.AddHours(5)
  Set-Reading 9 $next 60
  Assert-Event ($script:Alert -eq '额度快用完了：5h 9%') 'New known cycle low missing'
  Set-Reading 10 $next 7
  Assert-Event ($script:Alert -eq '额度快用完了：周 7%' -and -not $script:Look) 'A newly low window must take precedence'
  Set-Reading 12 $next 7
  Assert-Event ($script:Alert -eq '额度已恢复 · 5h 12%' -and -not $script:Look) 'Only the recovered window should be reported'
  $script:State.QuotaNotices = $null
  Set-Reading 9 $next 7
  Assert-Event (-not $script:Alert) 'Same-cycle fluctuation repeated low'
  Set-Reading 20 $next 12
  Assert-Event ($script:Alert -eq '额度已恢复 · 周 12%' -and $script:Look -eq 'star') 'Known-cycle deduplication failed'
  $script:State.QuotaNotices = $null
  Set-Reading 20 $next 13
  Assert-Event (-not $script:Alert -and -not $script:Look) 'Recovered windows repeated after restart'
  $script:Clock = $next.AddSeconds(1)
  Set-Reading 9 $null 20
  Assert-Event ($script:Alert -eq '额度快用完了：5h 9%') 'Recovered known cycle did not expire'
  $script:State.TaskWaiting = $true
  Set-Reading 70 $null
  $script:State.TaskWaiting = $false
  Set-Reading 8 $null
  Assert-Event ($script:Alert -eq '额度快用完了：5h 8%' -and -not $script:Look) 'A pending recovery resurfaced after a new low'
  Assert-Event (-not ([IO.File]::ReadAllText($noticeFile) -match 'alpha|beta')) 'Source leaked to the notification journal'
  Write-BalanceLog
  Assert-Event (-not [IO.File]::Exists($script:BalanceLogFile)) 'Official quota wrote an amount record'

  # Mix legacy rows and Export-Csv's quoted fields, across accounts and currencies.
  $script:LogIntervalSeconds = 1800
  $script:State = @{ AccountKind='balance'; AccountSource='alpha'; Currency='CNY'; BalanceValue=12.0 }
  $script:BaseX = -10; $script:BaseY = 20
  $script:Clock = [DateTimeOffset]::Parse('2026-07-10T11:00:00Z')
  [IO.File]::WriteAllLines($script:BalanceLogFile,[string[]]@(
    'timestamp,balance,currency,source,window',
    '2026-07-10 10:30:00,13.5,CNY,auto|alpha,"-10,20"'
  ))
  Write-BalanceLog
  $script:Clock = $script:Clock.AddSeconds(30)
  Write-BalanceLog
  Assert-Event (@(Import-Csv -LiteralPath $script:BalanceLogFile).Count -eq 2) 'Quoted timestamp bypassed the 30-minute interval'
  Assert-Event ((Get-HourlyCost) -eq 3) 'Incorrect hourly cost from mixed CSV'
  $initialCache = $script:State.BalanceHistory
  1..5 | ForEach-Object { Write-BalanceLog; Assert-Event ((Get-HourlyCost) -eq 3) 'Cached cost changed' }
  Assert-Event ([object]::ReferenceEquals($initialCache,$script:State.BalanceHistory)) 'An unchanged log was reloaded'
  $script:State.AccountSource = 'beta'
  Write-BalanceLog
  Assert-Event ($null -eq (Get-HourlyCost)) 'History carried across accounts'
  $script:State.AccountSource = 'alpha'
  $script:State.Currency = 'USD'
  Write-BalanceLog
  Write-BalanceLog
  Assert-Event ($null -eq (Get-HourlyCost)) 'Currency mismatch'
  $script:State.Currency = 'CNY'
  $script:Clock = $script:Clock.AddSeconds(1769)
  Write-BalanceLog
  Assert-Event (@(Import-Csv -LiteralPath $script:BalanceLogFile).Count -eq 4) 'Interval broken by source switching'
  $script:Clock = $script:Clock.AddSeconds(1)
  $script:State.BalanceValue = 9.5
  Write-BalanceLog
  Assert-Event ((Get-HourlyCost) -eq 4) 'Expected refreshed cost after 30 minutes'
  Write-BalanceLog -Force
  Assert-Event (@(Import-Csv -LiteralPath $script:BalanceLogFile).Count -eq 6) 'Missing forced exit sample'
  [IO.File]::AppendAllLines($script:BalanceLogFile,[string[]]@('2026-07-10 12:30:00,8.5,CNY,auto|alpha,"0,0"'))
  Assert-Event ((Get-HourlyCost) -eq 2.5) 'An external append was not reflected'
  $original = [IO.File]::ReadAllText($script:BalanceLogFile)
  $script:NoBalanceLog = $true
  $script:Clock = $script:Clock.AddHours(1)
  Write-BalanceLog
  Write-BalanceLog -Force
  Assert-Event ($null -eq (Get-HourlyCost)) 'Disabled history showed an hourly estimate'
  Assert-Event ([IO.File]::ReadAllText($script:BalanceLogFile) -ceq $original) 'Disabled history changed the CSV'
  $script:NoBalanceLog = $false
  'PASS: legacy low records, recovered quota, mixed windows, deferred and silent notices, isolated CSV intervals and cached hourly cost'
} finally {
  foreach ($file in $noticeFile,$script:BalanceLogFile) { if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) } }
  [IO.Directory]::Delete($script:DataDir)
}
