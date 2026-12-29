$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
. (Join-Path $PSScriptRoot '..\pet\sprite-frames.ps1')

# Exercise production handlers without showing a window or touching the mouse,
# accounts, supervisor, network, saved position or balance timer.
class PetLayer {
  static [int]$Left
  static [int]$Top
  static [void] MoveTo([IntPtr]$Handle, [int]$X, [int]$Y) {
    [PetLayer]::Left = $X
    [PetLayer]::Top = $Y
  }
}
function Assert-Drag($Ok, [string]$Message) { if (-not $Ok) { throw $Message } }
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
  (Join-Path $PSScriptRoot '..\pet\balance-pet.ps1'), [ref]$tokens, [ref]$errors)
Assert-Drag (-not $errors) 'Invalid pet script'
foreach ($name in 'Update-PetDrag','Complete-PetDrag','Set-Bob','Update-Balance','Set-AccountQueryFailure') {
  $fn = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
  }, $true)
  . ([scriptblock]::Create($fn.Extent.Text))
}
function Get-Handler([string]$Target, [string]$Method) {
  $call = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
      $node.Expression.Extent.Text -eq $Target -and $node.Member.Value -eq $Method
  }, $true)
  return $call.Arguments[0].ScriptBlock.GetScriptBlock()
}
$down = Get-Handler '$form' 'Add_MouseDown'
$move = Get-Handler '$form' 'Add_MouseMove'
$up = Get-Handler '$form' 'Add_MouseUp'
$due = Get-Handler '$balanceTimer' 'Add_Tick'
$anim = Get-Handler '$animTimer' 'Add_Tick'
$script:Form = [pscustomobject]@{ Capture = $false; Handle = [IntPtr]1 }
$script:Form | Add-Member ScriptMethod PointToScreen {
  param([Drawing.Point]$Location)
  [Drawing.Point]::new([PetLayer]::Left + $Location.X, [PetLayer]::Top + $Location.Y)
}
$balanceTimer = [pscustomobject]@{ Enabled = $true; Interval = 30000 }
$balanceTimer | Add-Member ScriptMethod Stop { $this.Enabled = $false }
$balanceTimer | Add-Member ScriptMethod Start { $this.Enabled = $true }
$script:NormalRefreshMs = 30000
function Get-ProviderConfig { @{} }
function Start-AccountClientQuery {
  param($Config)
  $script:Queries++
  if ($script:FailStart) { throw 'Synthetic error' }
  return @{ Active = $true }
}
function Complete-BalanceQuery {}
function Write-PetStatus {}
function Move-PetToCorner { param([switch]$OnlyIfOffscreen) }
function Save-PetPosition { $script:Saves++ }
function Show-AccountDetails { $script:Details++ }
function Get-TalkLine { 'fixture' }
function Get-FishClickAction { 'default' }
function Stop-FishAction {}
function Show-Bubble { $script:Bubbles++ }
function Sync-Frame {}
function Reset-Fixture {
  $script:Queries = $script:Saves = $script:Details = $script:Bubbles = 0
  $script:FailStart = $false
  $script:AccountTask = $null
  $script:Drag = @{ Active = $false }
  $script:Form.Capture = $false
  $script:State = @{
    Expression='normal'; NextBlinkAt=[datetime]::MaxValue; BubbleUntil=[datetime]::MinValue
    BobPhase=0; BadgeBounds=[Drawing.Rectangle]::new(20,420,300,60)
  }
  $script:BaseX = -300; $script:BaseY = 100; $script:Bob = 2
  [PetLayer]::MoveTo($script:Form.Handle,$script:BaseX,($script:BaseY + $script:Bob))
  $balanceTimer.Interval=30000; $balanceTimer.Start()
}
# All gestures originate at (-200, 202) on screen unless specified otherwise.
function New-Pointer([int]$Dx=0, [int]$Dy=0, [string]$Button='Left') {
  $x = -200 + $Dx - [PetLayer]::Left
  $y = 202 + $Dy - [PetLayer]::Top
  return [Windows.Forms.MouseEventArgs]::new([Windows.Forms.MouseButtons]$Button,1,$x,$y,0)
}

Reset-Fixture
& $down $form (New-Pointer)
for ($i=1; $i -le 50; $i++) {
  Set-Bob -Offset (($i % 7) - 3)
  & $move $form (New-Pointer $i)
}
& $up $form (New-Pointer 50)
Assert-Drag ($script:BaseX -eq -250 -and $script:BaseY -eq 100 -and $script:Saves -eq 1) 'Slow drag or breathing moved the saved coordinates incorrectly'
Assert-Drag (-not $form.Capture -and -not $script:Drag.Active -and -not $script:Queries -and -not $script:Bubbles) 'A drag was released as a click'

Reset-Fixture
& $down $form (New-Pointer)
& $due
Assert-Drag (-not $balanceTimer.Enabled -and -not $script:Queries) 'Auto refresh ran before release'
& $up $form (New-Pointer 0 -75)
& $up $form (New-Pointer 0 -75)
Assert-Drag ($script:BaseY -eq 25 -and $script:Saves -eq 1 -and $script:Queries -eq 1 -and -not $script:Bubbles) 'Final displacement without a preceding move or duplicate release mishandled'
Assert-Drag (-not $script:State.BalanceRefreshDue) 'The deferred tick was not consumed'

Reset-Fixture
$script:State.LastError='offline'; $balanceTimer.Interval=120000
& $down $form (New-Pointer)
& $due
& $move $form (New-Pointer 20)
& $up $form (New-Pointer)
Assert-Drag ($script:Saves -eq 1 -and $script:Queries -eq 1 -and $script:State.SilentAccountRetry) 'Returning to the initial point turned a retry into a manual click'
$script:AccountTask=$null
Set-AccountQueryFailure -Message 'still offline'
Assert-Drag ($balanceTimer.Enabled -and $balanceTimer.Interval -eq 240000) 'The deferred retry lost its backoff'

Reset-Fixture
$script:State.LastError='offline'; $balanceTimer.Interval=300000; $script:FailStart=$true
& $down $form (New-Pointer)
& $due
Set-Bob -Offset -3
& $move $form (New-Pointer 2 -2)
& $up $form (New-Pointer)
Assert-Drag ($script:Bubbles -eq 1 -and $script:Queries -eq 1 -and $script:Saves -eq 0 -and $script:BaseX -eq -300) 'Click jitter, bob or query startup failure led to a duplicate action'
Assert-Drag ($balanceTimer.Enabled -and $balanceTimer.Interval -eq 300000) 'Failure to launch did not resume the capped retry timer'

Reset-Fixture
& $down $form (New-Pointer 0 340)
& $up $form (New-Pointer 0 340)
Assert-Drag ($script:Details -eq 1 -and -not $script:Queries) 'A badge click performed a manual query'
& $down $form (New-Pointer 0 340)
& $due
$script:Form.Capture=$false
& $up $form (New-Pointer 0 340)
Assert-Drag ($script:Details -eq 2 -and $script:Queries -eq 1 -and -not $script:Bubbles) 'An ordinary badge release lost its details or deferred query'

Reset-Fixture
& $down $form (New-Pointer)
& $move $form (New-Pointer -20 15)
& $due
$script:Form.Capture=$false
& $anim
& $anim
& $up $form (New-Pointer)
Assert-Drag (-not $script:Drag.Active -and $script:Saves -eq 1 -and $script:Queries -eq 1 -and -not $script:Bubbles) 'Lost capture left the gesture active or duplicated its finish'

Reset-Fixture
& $down $form (New-Pointer)
& $due
& $move $form (New-Pointer -Button None)
& $up $form (New-Pointer)
Assert-Drag (-not $script:Drag.Active -and -not $form.Capture -and $script:Queries -eq 1 -and -not $script:Bubbles) 'A missing release became a click or dropped the deferred query'

Reset-Fixture
& $down $form (New-Pointer -Button Right)
& $up $form (New-Pointer -Button Right)
Assert-Drag (-not $form.Capture -and -not $script:Drag.Active -and -not $script:Queries -and -not $script:Bubbles) 'Right click entered the drag or query path'
'PASS: slow drag, bob, final displacement, capture loss, click and badge behavior, deferred refresh and retry backoff'
