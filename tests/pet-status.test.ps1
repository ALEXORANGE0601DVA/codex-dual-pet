$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'pet\balance-pet.ps1'
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors[0] }
$definition = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Write-PetStatus' }, $true)
. ([scriptblock]::Create($definition.Extent.Text))

function Get-RenderedExpression { if ($script:State.TaskWaiting) { 'waiting' } else { 'working' } }
function Get-RenderedBubble { '查询中.' + ('.' * $script:frame) }
function Get-WorkingFrame { $script:frame }
function Read-Status { [IO.File]::ReadAllText($script:PetStatusPath) | ConvertFrom-Json }

$script:PetStatusPath = Join-Path ([IO.Path]::GetTempPath()) ('pet-status-test-' + [guid]::NewGuid().ToString('N') + '.json')
$script:PetStatusSignature = ''
$script:LastPetStatusAt = [datetime]::MinValue
$script:PetScriptPath = $source
$script:PetProcessStartedAt = [datetime]::UtcNow.ToString('o')
$script:Form = @{ Visible = $true; Handle = [IntPtr]1 }
$script:State = @{ TaskBusy = $true; IsRefreshing = $true; BalanceText = 'quota fixture' }
$script:LookFiles = @()
$script:Usage = @{ Requests = 0; Output = 0 }
$script:BaseX = 30
$script:BaseY = 40
$script:frame = 0
$clock = [datetime]::UtcNow
try {
  Write-PetStatus -Now $clock
  $first = [IO.File]::ReadAllText($script:PetStatusPath)
  if ((Read-Status).pid -ne $PID) { throw 'First publication did not identify the running process.' }

  for ($i = 1; $i -lt 15; $i++) {
    $script:frame = $i % 4
    Write-PetStatus -Now $clock.AddSeconds($i)
  }
  if ([IO.File]::ReadAllText($script:PetStatusPath) -cne $first) { throw 'Animation or progress dots rewrote the status.' }

  Write-PetStatus -Now $clock.AddSeconds(15)
  if ((Read-Status).animation_frame -ne 2 -or (Read-Status).updated_at -eq ($first | ConvertFrom-Json).updated_at) { throw 'The heartbeat did not publish a fresh snapshot.' }

  $script:State.TaskWaiting = $true
  $script:BaseX = 80
  Write-PetStatus -Now $clock.AddSeconds(16)
  $status = Read-Status
  if (-not $status.task_waiting_for_user -or $status.location -ne '80,40') { throw 'Meaningful changes did not publish immediately.' }

  [IO.File]::Delete($script:PetStatusPath)
  Write-PetStatus -Now $clock.AddSeconds(17)
  if (-not (Read-Status).visible) { throw 'A missing status file was not restored.' }
  'PASS: status changes, heartbeat and suppressed animation writes'
} finally {
  [IO.File]::Delete($script:PetStatusPath)
}
