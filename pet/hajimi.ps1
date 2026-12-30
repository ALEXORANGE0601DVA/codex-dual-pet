# Local cutouts only. No animation host, background process or account client.
$script:HajimiNames = [ordered]@{
  anime='原版哈基米'; tang='糖猫玩偶'; classic='星猫娘'; prism='炫彩'
  eunuch='公公'; minister='丞相'; emperor='陛下'
}
$script:HajimiActions = [ordered]@{
  happy=@{ Name='开心'; File='sit_happy'; Line='今天也有好事发生喵！' }
  hug=@{ Name='抱大肥鱼'; File='sit_hug'; Line='抓到一只大肥鱼！' }
  sleep=@{ Name='趴着睡'; File='sit_sleep'; Line='借你的桌面打个盹……' }
  work=@{ Name='敲电脑'; File='noodle_work'; Line='我也来敲两行。' }
  held=@{ Name='拎起来'; File='noodle_held'; Line='轻一点，我会变长！' }
  reach=@{ Name='伸爪爪'; File='noodle_reach'; Line='再高一点就够到了！' }
  hang=@{ Name='倒挂'; File='hang'; Line='从这里看，世界是反的。' }
  panic=@{ Name='吓一跳'; File='noodle_panic'; Line='喵？！' }
}
$script:HajimiFrames = @{}

function Get-HajimiLooks {
  param([string]$Directory = (Join-Path $script:AssetDir 'hajimi'))
  $looks = [ordered]@{}
  foreach ($id in $script:HajimiNames.Keys) {
    if ([IO.File]::Exists((Join-Path $Directory "$id\sit.png"))) {
      $looks[$id] = $script:HajimiNames[$id]
    }
  }
  return $looks
}

function Get-HajimiArtPath {
  param([string]$Look, [string]$Pose='sit')
  if (-not $script:HajimiNames.Contains($Look)) { return }
  $file = 'sit'
  if ($Pose -eq 'blink' -and $Look -eq 'anime') { $file = 'sit_blink' }
  elseif ($script:HajimiActions.Contains($Pose)) {
    # The five portraits have no matching alternate poses. Manual previews
    # borrow the anime set and leave the user's selected portrait unchanged.
    if ($Look -ne 'tang') { $Look = 'anime' }
    $file = $script:HajimiActions[$Pose].File
  }
  return Join-Path $script:AssetDir "hajimi\$Look\$file.png"
}

function Stop-HajimiAction {
  $s = $script:State
  if ($s.HajimiAction.Line -and $s.Bubble -ceq $s.HajimiAction.Line) { $s.Bubble = '' }
  $s.HajimiAction = $null
}

function Close-HajimiPlayer {
  Stop-HajimiAction
  foreach ($entry in $script:HajimiFrames.Values) { $entry.Bitmap.Dispose() }
  $script:HajimiFrames.Clear()
}

# At most one regular, one blink and one action bitmap. Close each source
# file immediately so that missing / replaced local art is recoverable.
function Get-HajimiSprite {
  param([string]$Look, [string]$Pose)
  $slot = if ($Pose -in 'sit','blink') { $Pose } else { 'action' }
  $entry = $script:HajimiFrames[$slot]
  if ($entry.Look -eq $Look -and $entry.Pose -eq $Pose) { return $entry.Bitmap }
  $path = Get-HajimiArtPath $Look $Pose
  $src = [Drawing.Bitmap]::FromFile($path)
  try {
    if ($src.Width -gt 1024 -or $src.Height -gt 1024) { throw 'Oversized Hajimi sprite' }
    [void][PetArt]::AlphaBounds($src,8,$true)
    $bitmap = $src.Clone([Drawing.Rectangle]::new(0,0,$src.Width,$src.Height),[Drawing.Imaging.PixelFormat]::Format32bppPArgb)
  } finally { $src.Dispose() }
  if ($entry) { $entry.Bitmap.Dispose() }
  $script:HajimiFrames[$slot] = @{ Look=$Look; Pose=$Pose; Bitmap=$bitmap }
  return $bitmap
}

function Start-HajimiAction {
  param([string]$Id, [long]$Now = [Environment]::TickCount64)
  $s = $script:State
  if ($s.Character -ne 'hajimi' -or -not $script:HajimiActions.Contains($Id)) { return }
  Stop-HajimiAction
  $s.LastInteraction = Get-Date
  $s.HajimiAction = @{ Id=$Id; Until=$Now+3600 }
  if (-not (Test-PetBubbleProtected)) {
    $s.HajimiAction.Line = $script:HajimiActions[$Id].Line
    Show-Bubble -Text $s.HajimiAction.Line -Seconds 3.6
  }
}

function Select-HajimiLook {
  param([string]$Id)
  $s = $script:State
  if ($s.Character -ne 'hajimi' -or -not $script:HajimiLooks.Contains($Id)) { return }
  try { $null = Get-HajimiSprite $Id 'sit' }
  catch {
    if (-not (Test-PetBubbleProtected)) { Show-Bubble -Text '这张形象暂时无法加载，已保留原形象' -Seconds 4 }
    Sync-Frame
    return
  }
  Stop-HajimiAction
  $s.HajimiLook = $Id
  $s.LastInteraction = Get-Date
  $s.HajimiAction = @{ Id='preview'; Until=[Environment]::TickCount64+3000 }
  Update-CharacterMenu
  Save-PetPosition
  Sync-Frame -Force
  Write-PetStatus -Force
}

function Get-HajimiExpression {
  $s = $script:State
  if ($script:Drag.Active -and $script:Drag.Moved -and $s.HajimiLook -in 'anime','tang') { return 'held' }
  if ($s.HajimiAction) {
    if ($s.HajimiAction.Id -eq 'preview') { return 'normal' }
    return $s.HajimiAction.Id
  }
  if ($s.TaskWaiting) { return 'waiting' }
  if ($s.TaskBusy) { return 'working' }
  if ([datetime]::UtcNow -lt $s.CompletionUntil) { return 'happy' }
  if ($s.Expression -eq 'blink' -and $s.HajimiLook -ne 'anime') { return 'normal' }
  return $s.Expression
}

function Draw-HajimiSprite {
  param($G,[string]$Expression,[int]$Bob)
  $s = $script:State
  $look = $s.HajimiLook
  $paired = $look -in 'anime','tang'
  $pose = 'sit'
  if ($s.HajimiAction.Id -eq $Expression -or $Expression -eq 'held') { $pose=$Expression }
  elseif ($Expression -eq 'working' -and $paired) { $pose='work' }
  elseif ($Expression -eq 'happy' -and $paired) { $pose='happy' }
  elseif ($Expression -eq 'blink' -and $look -eq 'anime') { $pose='blink' }

  try { $sprite = Get-HajimiSprite $look $pose }
  catch {
    # Never allow a damaged optional pose to stop rendering the quota badge.
    Write-PetRuntimeLog -Event 'hajimi-art-error' -Details @{ look=$look; pose=$pose }
    if ($pose -eq 'sit') { throw }
    $sprite = Get-HajimiSprite $look 'sit'
  }
  $scale = 320.0 / [Math]::Max($sprite.Width,$sprite.Height)
  $w = [int]($sprite.Width*$scale)
  $h = [int]($sprite.Height*$scale)
  $G.DrawImage($sprite,[int](($script:CanvasW-$w)/2),(484+$Bob-$h),$w,$h)
  if ($Expression -eq 'working' -and -not $paired) {
    $chip = New-RoundedPath 16 (176+$Bob) 66 26 13
    $fill = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(243,14,116,113))
    try {
      $G.FillPath($fill,$chip)
      $G.DrawString('工作中',$script:FontStats,[Drawing.Brushes]::White,26,($Bob+180))
    } finally { $fill.Dispose(); $chip.Dispose() }
  } elseif ($Expression -eq 'happy' -and $pose -eq 'sit') {
    Draw-ExpressionEffect -G $G -Expression 'happy' -Bob $Bob -Bailong
  }
}

function Initialize-HajimiMenus {
  param($Looks,$Actions)
  foreach ($id in $script:HajimiLooks.Keys) {
    $option = $Looks.DropDownItems.Add($script:HajimiLooks[$id])
    $option.Tag = $id
    $option.Add_Click({ param($sender,$event) Select-HajimiLook $sender.Tag })
  }
  foreach ($id in $script:HajimiActions.Keys) {
    $option = $Actions.DropDownItems.Add($script:HajimiActions[$id].Name)
    $option.Tag = $id
    $option.Add_Click({
      param($sender,$event)
      Start-HajimiAction $sender.Tag
      Sync-Frame
      Write-PetStatus -Force
    })
  }
}
