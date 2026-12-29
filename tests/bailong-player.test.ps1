# Optional local artwork test. No visible window, credentials or account process.
param([string]$CacheDirectory = (Join-Path $env:LOCALAPPDATA 'CodexBalancePet\Bailong-v1'))
$ErrorActionPreference = 'Stop'
$pet = Join-Path $PSScriptRoot '..\pet'
. (Join-Path $pet 'sprite-frames.ps1')
. (Join-Path $pet 'bailong.ps1')
function Assert-Player($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Write-PetRuntimeLog {}
function Show-Bubble { param($Text, $Seconds) $script:State.Bubble = $Text }
$script:BailongClips = Get-BailongLibrary -Directory (Resolve-Path -LiteralPath $CacheDirectory).Path
Assert-Player ($script:BailongClips.Count -eq 29) 'Please import the 29 local clips first'
Assert-Player (-not (Get-BailongLibrary -Directory (Join-Path $pet 'missing-library'))) 'Expected fish-only fallback'

Add-Type -AssemblyName System.Drawing
$source = [IO.File]::ReadAllText((Join-Path $pet 'balance-pet.ps1'))
$code = [regex]::Match($source,'(?s)\$layerCode = @''\r?\n(.*?)\r?\n''@')
Add-Type -TypeDefinition $code.Groups[1].Value -ReferencedAssemblies @(
  [Drawing.Bitmap].Assembly.Location, [Drawing.Rectangle].Assembly.Location)
$script:Dragon = New-BailongPlayer
$script:State = @{ TaskWaiting=$false; TaskBusy=$false; BalanceText='test'; StatusColor='Ok'; ShowStats=$true; StatsText='2 tok/s' }
$script:Drag = @{ Active=$false; Moved=$false }
$script:Compositions = 0
function New-PetFrame {
  param($Expression,$Bubble,$BalanceText,$StatusColor,[ref]$BadgeBounds,[switch]$OverlayOnly)
  Assert-Player $OverlayOnly 'Fish rendered behind the dragon'
  $script:OverlayExpression = $Expression
  $script:Compositions++
  $BadgeBounds.Value = [Drawing.Rectangle]::new(20,490,300,66)
  $bmp = [Drawing.Bitmap]::new(340,562)
  $bmp.SetPixel(170,326,[Drawing.Color]::Red)
  return $bmp
}
function Read-LayerPixel($Layer,[int]$X,[int]$Y) {
  $bits = $Layer.GetType().GetField('Bits',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($Layer)
  return [Runtime.InteropServices.Marshal]::ReadInt32($bits, 4*($Y*340+$X))
}
try {
  $layer = Get-BailongLayer -Now 0
  Assert-Player ($script:Dragon.Id -ceq 'idle') 'Expected idle on first frame'
  Assert-Player ((Read-LayerPixel $layer 170 326) -eq [Drawing.Color]::Red.ToArgb()) 'Opaque overlay did not win'
  Assert-Player ((Read-LayerPixel $layer 0 0) -eq 0 -and (Read-LayerPixel $layer 171 326) -ne 0) 'Unexpected sprite transparency'
  Assert-Player ($null -eq (Get-BailongLayer -Now 5)) 'Redundant frame rendered'
  $next = Get-BailongLayer -Now 1000
  Assert-Player ($script:Dragon.Frame -eq 12 -and [object]::ReferenceEquals($layer,$next)) 'Elapsed time or native frame reuse failed'
  $script:State.StatsText='3 tok/s'
  $next = Get-BailongLayer -Now 1001
  Assert-Player ($next -and $script:Compositions -eq 2) 'Changed stats should repaint the same sprite'
  $null = Get-BailongLayer -Now 17000
  Assert-Player ($script:Dragon.Id -match '^idle0[3-6]$') 'Long idle did not select a new action'
  $script:State.WorkStartedAt=[datetime]::UtcNow
  $script:State.TaskBusy=$true
  $null = Get-BailongLayer -Now 17010
  Assert-Player ($script:Dragon.Id -eq 'work01') 'A new job must interrupt long idle'
  $null = Get-BailongLayer -Now 22010
  Assert-Player ($script:Dragon.Id -match '^work0[2-5]$') 'Expected work loop'
  $script:State.TaskWaiting=$true
  $null = Get-BailongLayer -Now 23000
  Assert-Player ($script:Dragon.Mode -eq 'waiting') 'Question did not pause work'
  $script:State.TaskWaiting=$false
  $script:State.WorkStartedAt=[datetime]::UtcNow.AddSeconds(-60)
  $null = Get-BailongLayer -Now 24000
  Assert-Player ($script:Dragon.Id -match '^work0[2-5]$') 'Resume repeated the opening'
  $script:Drag.Active = $script:Drag.Moved = $true
  $null = Get-BailongLayer -Now 25000
  Assert-Player ($script:Dragon.Id -eq 'drag') 'Drag ignored'
  $script:Drag.Active=$false
  Start-BailongAction 'landing'
  $null = Get-BailongLayer -Now 25500
  Assert-Player ($script:Dragon.Id -eq 'landing') 'Landing ignored'
  $script:State.TaskBusy=$false
  $now=30000
  foreach ($id in $script:BailongClips.Keys) {
    Start-BailongAction $id
    $null = Get-BailongLayer -Now $now
    Assert-Player ($script:Dragon.Id -ceq $id -and $script:Dragon.Frame -eq 0) "Failed to start $id"
    $now += $script:BailongClips[$id].Duration - 1
    $null = Get-BailongLayer -Now $now
    Assert-Player ($script:Dragon.Frame -eq $script:BailongClips[$id].Count - 1) "Wrong final frame for $id"
    $now++
  }
  $null = Get-BailongLayer -Now $now
  Assert-Player ($script:Dragon.Mode -eq 'idle') 'One-shot did not release'
  foreach ($auto in $true,$false) {
    Start-BailongAction '18' -Automatic:$auto
    $null = Get-BailongLayer -Now $now
    Assert-Player ($script:Dragon.Id -eq '18') 'Celebration never began'
    $script:State.TaskBusy = $true
    $null = Get-BailongLayer -Now ($now + 100)
    Assert-Player (($script:Dragon.Mode -eq 'work') -eq $auto) 'A new task should interrupt only automatic celebrations'
    $script:State.TaskBusy = $false
    $now += 10000
    $null = Get-BailongLayer -Now $now
  }
  # Talking must not consume an open detail, a one-time alert or an input prompt.
  foreach ($case in @(
      @{ Flag='AccountDetailOpen'; Text='account' }, @{ Flag='UsageDetailOpen'; Text='usage' },
      @{ Flag='TaskWaiting'; Text='' }, @{ Text='额度快用完了：5h 8%' },
      @{ Text='额度已恢复 · 5h 90%' }, @{ Text='查询失败：offline' }
  )) {
    if ($case.Flag) { $script:State[$case.Flag] = $true }
    $script:State.Bubble = $case.Text
    Start-BailongAction '01' -Talk
    $null = Get-BailongLayer -Now $now -Bubble $script:State.Bubble
    Assert-Player ($script:State.Bubble -ceq $case.Text -and $script:Dragon.Id -eq '01') "Interrupted $($case.Text) or lost action"
    if ($case.Flag) { $script:State[$case.Flag] = $false }
    $now += 10000
  }
  $script:State.Bubble = 'ordinary'
  Start-BailongAction '01' -Talk
  Assert-Player ($script:State.Bubble -ceq $script:BailongClips['01'].Line) 'Ordinary interaction lost its line'
  $script:State.Bubble = ''
  $null = Get-BailongLayer -Now $now
  $now += 10000

  # Animated idle should preview like a still while preserving the question overlay.
  $script:State.TaskBusy = $true
  foreach ($waiting in $false,$true) {
    $script:State.TaskWaiting = $waiting
    $null = Get-BailongLayer -Now $now
    Set-BailongLook -Id dynamic -Preview -Now $now
    $null = Get-BailongLayer -Now $now
    Assert-Player ($script:Dragon.Mode -eq 'idle') 'Animated preview did not start'
    $null = Get-BailongLayer -Now ($now + 2999)
    Assert-Player ($script:Dragon.Mode -eq 'idle' -and $script:State.TaskBusy) 'Animated preview ended early or changed task state'
    Assert-Player (($script:OverlayExpression -eq 'waiting') -eq $waiting) 'Preview changed the question overlay'
    $null = Get-BailongLayer -Now ($now + 3000)
    $expected = if ($waiting) { 'waiting' } else { 'work' }
    Assert-Player ($script:Dragon.Mode -eq $expected) 'Animated preview did not resume the task'
    $now += 4000
  }
  $script:State.TaskWaiting = $script:State.TaskBusy = $false
  'PASS: protected details and alerts, dynamic preview, question overlay and task resume'

  # Stills are optional, independent of the animation archive and loaded only on demand.
  $script:BailongLooks = Get-BailongLooks -Directory (Join-Path $CacheDirectory 'looks')
  if ($script:BailongLooks.Count) {
    $artCode = [regex]::Match($source,'(?s)\$artCode = @''\r?\n(.*?)\r?\n''@')
    Add-Type -TypeDefinition $artCode.Groups[1].Value -ReferencedAssemblies @(
      [Drawing.Bitmap].Assembly.Location, [Drawing.Rectangle].Assembly.Location)
    foreach ($id in $script:BailongLooks.Keys) {
      Set-BailongLook -Id $id -Preview -Now $now
      $layer = Get-BailongLayer -Now $now
      Assert-Player ($layer -and $script:Dragon.Id -ceq "look-$id" -and -not $script:Dragon.Archive) "Failed to select $id"
      Assert-Player ($null -eq (Get-BailongLayer -Now ($now + 5000))) 'Static look redrawn without changes'
      $script:State.TaskBusy = $true
      $null = Get-BailongLayer -Now ($now + 5010)
      Assert-Player ($script:Dragon.Mode -eq 'work') 'Static look blocked a new task'
      Set-BailongLook -Id $id -Preview -Now ($now + 5020)
      $null = Get-BailongLayer -Now ($now + 6000)
      Assert-Player ($script:Dragon.Id -eq "look-$id") 'Task preview not shown'
      $null = Get-BailongLayer -Now ($now + 8020)
      Assert-Player ($script:Dragon.Mode -eq 'work') 'Preview did not release the task animation'
      $script:State.TaskBusy = $false
      Start-BailongAction '18'
      $null = Get-BailongLayer -Now ($now + 8050)
      Assert-Player ($script:Dragon.Id -ceq '18') 'Completion suppressed'
      $now += 13000
      $null = Get-BailongLayer -Now $now
      Assert-Player ($script:Dragon.Id -ceq "look-$id") 'Idle preference lost'
    }
    if ($script:BailongLooks.Count -eq 4) {
      $script:State.SmartLooks = $true
      $script:IdleSleepSeconds = 150
      Set-BailongLook -Id happy
      $script:State.LastInteraction = (Get-Date).AddSeconds(-151)
      $null = Get-BailongLayer -Now $now
      Assert-Player ($script:Dragon.Id -eq 'look-daze') 'Idle daze missing'
      $script:State.LowBalance = $true
      $null = Get-BailongLayer -Now $now
      Assert-Player ($script:Dragon.Id -eq 'look-puff') 'Low balance expression missing'
      $script:State.LowBalance = $false
      Show-SmartLook -Id star -Now $now
      $null = Get-BailongLayer -Now $now
      Assert-Player ($script:Dragon.Id -eq 'look-star') 'Recovery expression missing'
      $script:State.TaskWaiting = $true
      $null = Get-BailongLayer -Now ($now + 1)
      Assert-Player ($script:Dragon.Mode -eq 'waiting') 'Smart expression masked a question'
      $script:State.TaskWaiting = $false
      $now += 5000
      $null = Get-BailongLayer -Now $now
      Assert-Player ($script:Dragon.Id -eq 'look-daze') 'Recovery did not expire'
      $script:State.SmartLooks = $false
      $null = Get-BailongLayer -Now $now
      Assert-Player ($script:Dragon.Id -eq 'look-happy' -and $script:State.BailongLook -eq 'happy') 'Smart expressions erased a manual choice'
    }
    Set-BailongLook -Id dynamic
    $null = Get-BailongLayer -Now ($now + 1)
    Assert-Player (-not $script:Dragon.LookPixels -and $script:Dragon.Mode -eq 'idle') 'Original animated idle not restored'
    "PASS: $($script:BailongLooks.Count) optional idle looks, no redundant repaints, preview and task transitions"
  }
  $archive = $script:Dragon.Archive
  Close-BailongPlayer
  try { $null = $archive.GetEntry('0.bgra').Open(); throw 'Unreleased clip' } catch [ObjectDisposedException] {}
  'PASS: local player, layer reuse, overlay, alpha, clock, idle, task, drag, wait, resume, all actions, cleanup'
} finally { Close-BailongPlayer }
