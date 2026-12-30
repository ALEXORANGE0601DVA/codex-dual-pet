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
Assert-Hajimi (-not (Compare-Object $looks @($script:HajimiLooks.Keys) -CaseSensitive)) 'Wrong Hajimi look set'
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
$script:BaseX = 12
$script:BaseY = 40
$script:LookFiles = @(Get-PetLookFiles $script:AssetDir)
$script:LookIndex = 1
$script:Sprites = @{}
$script:FishActions = Get-FishActions
$script:State = @{
  Character='fish'; HajimiLook='anime'; BailongLook='puff'; SmartLooks=$true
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
  $actionButtons = @($itemHajimiActions.DropDownItems | Where-Object Tag)
  Assert-Hajimi (-not (Compare-Object $looks $lookButtons.Tag -CaseSensitive)) 'Missing look menu entries'
  Assert-Hajimi (-not (Compare-Object $poses $actionButtons.Tag -CaseSensitive)) 'Missing action menu entries'
  foreach ($button in $lookButtons) {
    $button.PerformClick()
    $saved = Get-SavedState
    Assert-Hajimi ($button.Checked -and $saved.Character -eq 'hajimi' -and $saved.HajimiLook -eq $button.Tag) 'Hajimi selection did not persist'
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
