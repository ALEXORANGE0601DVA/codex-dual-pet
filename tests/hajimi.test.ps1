# Exercise real menu callbacks and persisted preferences without showing a form,
# polling Codex, querying an account or reading the user's optional dragon cache.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$pet = Join-Path $PSScriptRoot '..\pet'
$script:AssetDir = Join-Path $pet 'assets'
foreach ($module in 'sprite-frames','fish','fish-effects','bailong','hajimi') {
  . (Join-Path $pet "$module.ps1")
}

function Assert-Hajimi($ok, [string]$reason) { if (-not $ok) { throw $reason } }
function Sync-Frame {}
function Clear-WorkingFrameCache {}
function Write-PetStatus {}
function Update-Balance { throw 'Changing a look or playing an action requested account data' }
function Write-PetRuntimeLog { param($Event) throw $Event }

$source = [IO.File]::ReadAllText((Join-Path $pet 'balance-pet.ps1'))
$tokens = $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
Assert-Hajimi (-not $errors.Count) 'Pet script failed to parse'
foreach ($name in 'Import-Bitmap','Get-RenderedExpression','Get-WorkingFrame','Set-PetCharacter','Update-CharacterMenu','Get-SavedState','Save-PetPosition','Show-Bubble') {
  $fn = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name}, $true)
  . ([scriptblock]::Create($fn.Extent.Text))
}
$art = [regex]::Match($source, '(?s)\$artCode = @''\r?\n(.*?)\r?\n''@').Groups[1].Value
Add-Type -TypeDefinition $art -ReferencedAssemblies @([Drawing.Bitmap].Assembly.Location,[Drawing.Rectangle].Assembly.Location)
$start = $source.IndexOf('$menu = New-Object System.Windows.Forms.ContextMenuStrip')
$end = $source.IndexOf('Connect-PetContextMenu -Form', $start)
$buildMenu = [scriptblock]::Create($source.Substring($start, $end - $start))

$looks = 'anime','tang','classic','prism','eunuch','minister','emperor'
$poses = 'happy','hug','sleep','work','held','reach','hang','panic'
$script:HajimiLooks = Get-HajimiLooks
if (-not (Test-Path -LiteralPath (Join-Path $script:AssetDir 'hajimi'))) {
  Assert-Hajimi (-not $script:HajimiLooks.Count) 'Detected Hajimi without assets'
  'PASS: No optional Hajimi assets present, skipped art checks'
  return
}
$jimiCounts = [ordered]@{jimiq=33; jimistd=32}
$jimiLooks = @($jimiCounts.Keys | Where-Object {
  [IO.File]::Exists((Join-Path $script:AssetDir "hajimi\$_\sit.png"))
})
$expectedLooks = $looks + $jimiLooks
Assert-Hajimi (-not (Compare-Object $expectedLooks @($script:HajimiLooks.Keys) -CaseSensitive)) 'Wrong Hajimi look set'
$decoded = @{}
$selected = @{}
foreach ($look in $looks) {
  $paths = foreach ($pose in @('sit') + $poses) {
    $path = Get-HajimiArtPath -Look $look -Pose $pose
    Assert-Hajimi ([IO.File]::Exists($path)) "Missing PNG for $look / $pose"
    if (-not $decoded[$path]) {
      $image = [Drawing.Bitmap]::FromFile($path)
      try { [void][PetArt]::AlphaBounds($image, 8, $true) }
      finally { $image.Dispose() }
      $decoded[$path] = $true
    }
    $path
  }
  Assert-Hajimi (@($paths | Sort-Object -Unique).Count -eq $poses.Count + 1) "Repeated placeholder for $look"
  Assert-Hajimi (-not $selected[$paths[0]]) "Idle cutout reused for $look"
  $selected[$paths[0]] = $true
}

$script:StateFile = Join-Path ([IO.Path]::GetTempPath()) ('pet-hajimi-' + [guid]::NewGuid().ToString('N') + '.json')
$script:CanvasW = 340
# Hash actual painted pixels to catch a renderer that draws one fallback for every pose.
function Get-HajimiFrameHash {
  $frame = [Drawing.Bitmap]::new($script:CanvasW,562)
  $stream = [IO.MemoryStream]::new()
  try {
    $g = [Drawing.Graphics]::FromImage($frame)
    try { Draw-HajimiSprite -G $g -Expression (Get-RenderedExpression) -Bob 0 }
    finally { $g.Dispose() }
    $box = [PetArt]::AlphaBounds($frame,8,$true)
    Assert-Hajimi ($box[1]+$box[3] -le 484) 'Hajimi frame overlapped the quota badge'
    $frame.Save($stream,[Drawing.Imaging.ImageFormat]::Bmp)
    $stream.Position = 0
    return (Get-FileHash -InputStream $stream).Hash
  } finally { $stream.Dispose(); $frame.Dispose() }
}
$script:BaseX = 12
$script:BaseY = 40
$script:LookFiles = @(Get-PetLookFiles $script:AssetDir)
$script:LookIndex = 1
$script:Sprites = @{}
$script:FishActions = Get-FishActions
$script:State = @{
  Character='fish'; HajimiLook='anime'; HajimiIdle=@{}; BailongLook='puff'; SmartLooks=$true
  FishClickActions=@{}; NoActivate=$true; ShowStats=$true; BodyPercent=85; BadgePercent=120
  TaskBusy=$false; TaskWaiting=$false; Expression='normal'; CompletionUntil=[datetime]::MinValue
}
$script:State.FishClickActions[[IO.Path]::GetFileNameWithoutExtension($script:LookFiles[1])] = 'hearts'
$script:BailongClips = [ordered]@{'01'=@{Name='Fixture'}}
$script:BailongLooks = [ordered]@{puff=@{Name='Fixture'; Path=$script:LookFiles[0]}}
try {
  . $buildMenu
  Update-CharacterMenu
  $itemDragon.PerformClick()
  Assert-Hajimi ($itemDragon.Checked -and $script:Dragon -and $script:State.Character -eq 'bailong') 'Failed to select dragon'
  Show-Bubble -Text 'Fixture detail' -AccountDetails
  $itemHajimi.PerformClick()
  Assert-Hajimi ($itemHajimi.Checked -and -not ($itemFish.Checked -or $itemDragon.Checked -or $script:Dragon) -and
    $itemHajimiLook.Available -and $itemHajimiActions.Available -and
    -not ($itemLook.Available -or $itemFishActions.Available -or $itemBailongLook.Available -or $itemActions.Available)) 'Wrong character menus'

  $lookButtons = @($itemHajimiLook.DropDownItems | Where-Object Tag)
  Assert-Hajimi (-not (Compare-Object $expectedLooks $lookButtons.Tag -CaseSensitive)) 'Missing look menu entries'

  # Exercise both optional packs before returning to the original seven. The action
  # submenu can be rebuilt on each look change, so always use the live buttons.
  $pin = @{jimiq='pat'; jimistd='sleep'}
  $pinnedFrames = @{}
  foreach ($look in $jimiLooks) {
    ($itemHajimiLook.DropDownItems | Where-Object Tag -eq $look).PerformClick()
    $saved = Get-SavedState
    Assert-Hajimi ($saved.Character -eq 'hajimi' -and $saved.HajimiLook -eq $look -and (Get-HajimiIdle $look) -eq 'sit') "Invalid initial look $look"
    $catalog = Get-JimiPoses $look
    $groups = @($itemHajimiActions.DropDownItems | Where-Object HasDropDownItems)
    $buttons = @($groups | ForEach-Object { $_.DropDownItems | Where-Object Tag })
    Assert-Hajimi ($groups.Count -eq 3 -and $catalog.Count -eq $jimiCounts[$look] -and
      -not (Compare-Object @($catalog.Keys) $buttons.Tag -CaseSensitive)) "Incorrect actions for $look"
    $frames = @{}
    foreach ($button in $buttons) {
      $id = $button.Tag
      $path = Get-HajimiArtPath -Look $look -Pose $id
      Assert-Hajimi ([IO.File]::Exists($path) -and $path -eq (Join-Path $script:AssetDir "hajimi\$look\$id.png")) "Missing or incorrect art for $look / $id"
      $button.PerformClick()
      Assert-Hajimi ($script:State.HajimiAction.Id -eq $id -and -not $script:State.TaskBusy) "Wrong action for $look / $id"
      $frames[$id] = Get-HajimiFrameHash
      Assert-Hajimi ($script:HajimiFrames.Count -le 3) "Unbounded sprite cache for $look / $id"
    }
    Assert-Hajimi (@($frames.Values | Sort-Object -Unique).Count -eq $catalog.Count) "Repeated frame in $look"
    Set-HajimiIdle $pin[$look]
    Stop-HajimiAction
    $pinnedFrames[$look] = $frames[$pin[$look]]
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $pinnedFrames[$look] -and (Get-SavedState).HajimiIdle[$look] -eq $pin[$look]) "Failed to set idle pose for $look"
    Start-HajimiAction 'write'
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $frames.write) "Pinned pose blocked playback for $look"
    Stop-HajimiAction
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $pinnedFrames[$look]) "Playback replaced idle pose for $look"
    $script:State.TaskBusy = $true
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $frames.write) "Wrong work pose for $look"
    $script:State.TaskWaiting = $true
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $frames.attention) "Wrong waiting pose for $look"
    $script:State.TaskBusy = $script:State.TaskWaiting = $false
    $script:State.CompletionUntil = [datetime]::UtcNow.AddSeconds(5)
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $frames.done) "Wrong completion pose for $look"
    $script:State.CompletionUntil = [datetime]::MinValue
    $script:Drag = @{Active=$true; Moved=$true}
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $frames.annoyed) "Wrong drag pose for $look"
    $script:Drag.Active = $false
    Assert-Hajimi ((Get-HajimiFrameHash) -eq $pinnedFrames[$look]) "Lost idle after drag for $look"
  }
  foreach ($look in $looks) {
    $button = $itemHajimiLook.DropDownItems | Where-Object Tag -eq $look
    $button.PerformClick()
    $saved = Get-SavedState
    Assert-Hajimi ($button.Checked -and $saved.Character -eq 'hajimi' -and $saved.HajimiLook -eq $button.Tag) 'Hajimi selection did not persist'
    $actionButtons = @($itemHajimiActions.DropDownItems | Where-Object Tag)
    Assert-Hajimi (-not (Compare-Object $poses $actionButtons.Tag -CaseSensitive)) "Unexpected actions on $look"
  }
  foreach ($button in $actionButtons) {
    $button.PerformClick()
    Assert-Hajimi ($script:State.HajimiAction.Id -eq $button.Tag -and -not $script:State.TaskBusy) 'Wrong action or unintended task change'
  }
  Assert-Hajimi ($script:State.AccountDetailOpen -and $script:State.Bubble -eq 'Fixture detail') 'Lost an open account detail'
  Assert-Hajimi ($saved.BailongLook -eq 'puff' -and $saved.SmartLooks -and $saved.Look -eq $script:LookFiles[1]) 'Switching overwrote previous roles'
  Restore-FishClickActions $saved.FishClickActions
  $itemFish.PerformClick()
  Assert-Hajimi ($itemFish.Checked -and $itemLook.Available -and -not $itemHajimiLook.Available -and
    -not $script:State.HajimiAction -and (Get-FishClickAction) -eq 'hearts' -and
    (Get-SavedState).HajimiLook -eq $saved.HajimiLook) 'Fish switch lost saved preferences or kept the Hajimi action'

  # Rebuild the same menu as on a machine with no optional dragon assets.
  $menu.Dispose()
  $script:BailongClips = $null
  $script:BailongLooks = [ordered]@{}
  . $buildMenu
  Update-CharacterMenu
  Assert-Hajimi ($itemCharacter.Available -and $itemHajimi.Available -and $itemHajimi.Enabled) 'Hajimi depends on the optional dragon'
  $itemHajimi.PerformClick()
  Assert-Hajimi ($script:State.Character -eq 'hajimi' -and $script:State.HajimiLook -eq $saved.HajimiLook) 'Hajimi did not restore its independent look'
  $script:State.HajimiIdle = (Get-SavedState).HajimiIdle
  foreach ($look in $jimiLooks) {
    Select-HajimiLook $look
    Stop-HajimiAction
    Assert-Hajimi ((Get-HajimiIdle $look) -eq $pin[$look] -and (Get-HajimiFrameHash) -eq $pinnedFrames[$look]) "Lost independent idle pose for $look"
  }
  $script:State.TaskBusy = $true
  Select-HajimiLook 'anime'
  Assert-Hajimi ((Get-RenderedExpression) -eq 'normal') 'Look preview hidden by work'
  Stop-HajimiAction
  Assert-Hajimi ((Get-RenderedExpression) -eq 'working' -and (Get-WorkingFrame) -eq 0) 'Wrong working state'
  Start-HajimiAction 'hug'
  Assert-Hajimi ((Get-RenderedExpression) -eq 'hug') 'Manual action hidden by work'
  $script:Drag = @{Active=$true; Moved=$true}
  Assert-Hajimi ((Get-RenderedExpression) -eq 'held') 'Drag did not lift the pet'
  $script:Drag.Active = $false
  Assert-Hajimi ((Get-RenderedExpression) -eq 'hug') 'Drag release lost action'
  Stop-HajimiAction
  Assert-Hajimi ((Get-RenderedExpression) -eq 'working') 'Action did not restore work'
  $script:State.TaskWaiting = $true
  Assert-Hajimi ((Get-RenderedExpression) -eq 'waiting') 'Waiting did not override work'
  $script:State.TaskBusy = $script:State.TaskWaiting = $false
  foreach ($pose in @('blink') + $poses) {
    $null = Get-HajimiSprite 'anime' $pose
    Assert-Hajimi ($script:HajimiFrames.Count -le 3) 'Sprite cache exceeded three frames'
  }
  $itemFish.PerformClick()
  Assert-Hajimi ($script:HajimiFrames.Count -eq 0) 'Sprite cache survived role change'
  Assert-Hajimi ((Get-SavedState).Character -eq 'fish') 'Switch to fish did not clear the saved role'
  'PASS: Hajimi cutouts, menu actions, third-role persistence and optional dragon support'
} finally {
  Close-HajimiPlayer
  Close-BailongPlayer
  if ($menu) { $menu.Dispose() }
  [IO.File]::Delete($script:StateFile)
}
