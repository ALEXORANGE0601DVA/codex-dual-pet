# Local cutouts only. No animation host, background process or account client.
$script:HajimiNames = [ordered]@{
  anime='原版哈基米'; tang='糖猫玩偶'; classic='星猫娘'; prism='炫彩'
  eunuch='公公'; minister='丞相'; emperor='陛下'
  jimiq='基米奈Q版'; jimistd='基米奈标准版'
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

# These are pose IDs, never paths supplied by preferences. Both skins share
# the order below. Each group fits in three rows of four cards.
$script:JimiGroups = [ordered]@{
  '日常' = [ordered]@{
    sit='默认站姿'; 'idle-two'='双手捧心'; 'idle-three'='乖巧站立'; front='正面站姿'; standee='立牌'
    greet='早安'; 'greet-noon'='午安'; 'greet-evening'='傍晚好'; 'greet-night'='晚安'
    stretch='伸懒腰'; yawn='打哈欠'; sleep='打瞌睡'; hum='哼小曲'
  }
  '工作' = [ordered]@{
    think='思考'; search='找线索'; read='读书'; write='写笔记'; delegate='派帮手'; run='出发'
    attention='等你回复'; done='完成啦'; failed='出错了'; tired='好累呀'; swamped='忙不过来'
  }
  '互动' = [ordered]@{
    pat='摸摸头'; react='好耶'; proud='得意'; annoyed='气鼓鼓'; float='漂浮'; drawing='画画'; bye='挥手再见'
    'peek-out'='左探头'; 'peek-out-right'='右探头'; 'peek-in'='左偷看'; 'peek-in-right'='右偷看'
    peek='左探头'; 'peek-right'='右探头'; 'peek-wide'='左偷看'; 'peek-wide-right'='右偷看'
  }
}
$script:JimiPoses = @{}
$script:JimiLines = @{
  pat='再摸一下嘛。'; react='好耶！'; proud='这次交给我！'; bye='下次见！'; float='轻飘飘的～'
  greet='早上好呀！'; 'greet-noon'='记得吃午饭。'; 'greet-evening'='傍晚好！'; 'greet-night'='晚安，做个好梦。'
  think='让我想想……'; search='找到线索啦！'; read='我再读一遍。'; write='记下来啦。'; sleep='呼……'
}

function Get-JimiPoses {
  param([string]$Look)
  return $script:JimiPoses[$Look]
}

function Get-HajimiIdle {
  param([string]$Look)
  if ($script:JimiPoses[$Look] -and $script:State.HajimiIdle) {
    $id = $script:State.HajimiIdle[$Look]
    if ($id -is [string] -and $script:JimiPoses[$Look].Contains($id)) { return $id }
  }
  return 'sit'
}

function Set-HajimiIdle {
  param([string]$Id)
  $s = $script:State
  $look = $s.HajimiLook
  if ($s.Character -ne 'hajimi' -or -not $script:JimiPoses[$look] -or -not $script:JimiPoses[$look].Contains($Id)) { return }
  try { $null = Get-HajimiSprite $look $Id }
  catch {
    if (-not (Test-PetBubbleProtected)) { Show-Bubble -Text '这张姿势暂时无法加载，已保留待机形象' -Seconds 4 }
    return
  }
  if (-not $s.HajimiIdle) { $s.HajimiIdle = @{} }
  $s.HajimiIdle[$look] = $Id
  Select-HajimiLook $look
}

function Get-HajimiActionSet {
  param([string]$Look)
  if ($script:JimiPoses[$Look] -or $Look -eq 'tang') { return $Look }
  return 'anime'
}

function Get-HajimiLooks {
  param([string]$Directory = (Join-Path $script:AssetDir 'hajimi'))
  $looks = [ordered]@{}
  $script:JimiPoses.Clear()
  foreach ($id in $script:HajimiNames.Keys) {
    if ([IO.File]::Exists((Join-Path $Directory "$id\sit.png"))) {
      $looks[$id] = $script:HajimiNames[$id]
      if ($id -in 'jimiq','jimistd') {
        $poses = [ordered]@{}
        foreach ($group in $script:JimiGroups.Values) {
          foreach ($pose in $group.Keys) {
            if ([IO.File]::Exists((Join-Path $Directory "$id\$pose.png"))) { $poses[$pose] = $group[$pose] }
          }
        }
        $script:JimiPoses[$id] = $poses
      }
    }
  }
  return $looks
}

function Get-HajimiArtPath {
  param([string]$Look, [string]$Pose='sit')
  if (-not $script:HajimiNames.Contains($Look)) { return }
  $file = 'sit'
  if ($Look -in 'jimiq','jimistd') {
    if ($script:JimiPoses[$Look] -and $script:JimiPoses[$Look].Contains($Pose)) { $file = $Pose }
  }
  elseif ($Pose -eq 'blink' -and $Look -eq 'anime') { $file = 'sit_blink' }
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
  if ($s.Character -ne 'hajimi') { return }
  $poses = $script:JimiPoses[$s.HajimiLook]
  if ($poses) {
    if (-not $poses.Contains($Id)) { return }
    $line = $script:JimiLines[$Id]
  } else {
    if (-not $script:HajimiActions.Contains($Id)) { return }
    $line = $script:HajimiActions[$Id].Line
  }
  Stop-HajimiAction
  $s.LastInteraction = Get-Date
  $s.HajimiAction = @{ Id=$Id; Until=$Now+3600 }
  if ($line -and -not (Test-PetBubbleProtected)) {
    $s.HajimiAction.Line = $line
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
  if ($script:Drag.Active -and $script:Drag.Moved -and $s.HajimiLook -in 'anime','tang','jimiq','jimistd') { return 'held' }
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
  $jimi = $script:JimiPoses[$look]
  $paired = $look -in 'anime','tang','jimiq','jimistd'
  $pose = 'sit'
  if ($jimi) {
    $pose = if ($s.HajimiAction.Id -eq $Expression) { $Expression }
            else {
              switch ($Expression) {
                'held'    { 'annoyed' }
                'working' { 'write' }
                'waiting' { 'attention' }
                'happy'   { 'done' }
                'sleepy'  { 'sleep' }
                'sad'     { 'failed' }
                default   { Get-HajimiIdle $look }
              }
            }
    if (-not $jimi.Contains($pose)) { $pose = Get-HajimiIdle $look }
  }
  elseif ($s.HajimiAction.Id -eq $Expression -or $Expression -eq 'held') { $pose=$Expression }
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
  Update-HajimiActionMenu $Actions
}

function Update-HajimiActionMenu {
  param($Actions)
  $look = $script:State.HajimiLook
  $poses = $script:JimiPoses[$look]
  $mode = if ($poses) { $look } else { 'classic' }
  if ($Actions.Tag -ne $mode) {
    # Dispose the old groups as well as their click callbacks.
    while ($Actions.DropDownItems.Count) {
      $old = $Actions.DropDownItems[0]
      $Actions.DropDownItems.RemoveAt(0)
      $old.Dispose()
    }
    $Actions.Tag = $mode
    $play = {
      param($sender,$event)
      Start-HajimiAction $sender.Tag
      Sync-Frame
      Write-PetStatus -Force
    }
    if ($poses) {
      foreach ($group in $script:JimiGroups.Keys) {
        $ids = @($script:JimiGroups[$group].Keys | Where-Object { $poses.Contains($_) })
        if (-not $ids.Count) { continue }
        $parent = $Actions.DropDownItems.Add($group)
        foreach ($id in $ids) {
          $option = $parent.DropDownItems.Add($poses[$id])
          $option.Tag = $id
          $option.Add_Click($play)
        }
      }
    } else {
      foreach ($id in $script:HajimiActions.Keys) {
        $option = $Actions.DropDownItems.Add($script:HajimiActions[$id].Name)
        $option.Tag = $id
        $option.Add_Click($play)
      }
    }
  }
  if ($poses) {
    $idle = Get-HajimiIdle $look
    foreach ($group in $Actions.DropDownItems) {
      foreach ($option in $group.DropDownItems) { $option.Checked = $option.Tag -eq $idle }
    }
  }
}
