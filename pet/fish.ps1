# Use the file stem as the stable key. Adding a PNG must not move another look's shortcut.
function Get-FishLookLabel {
  param([string]$File)
  $key = [IO.Path]::GetFileNameWithoutExtension($File)
  if ($key -eq 'pet-base') { return '默认   叉腰小鲸' }
  $names = @{
    '01'='无语凝视'; '02'='抱紧小鲸'; '03'='歪头冒汗'; '04'='给我爬'
    '05'='侧躺摸鱼'; '06'='乖巧坐好'; '07'='工位喝茶'; '08'='又画饼了'
    '09'='交测试单'; '10'='趴平放空'; '11'='埋头写字'; '12'='抱鲸入睡'
  }
  $id = $key -replace '^pet-look-',''
  if ($names.ContainsKey($id)) { return "$id      $($names[$id])" }
  return ('自定义   ' + $id.Replace('&','&&'))
}

function Get-FishActions {
  $actions = [ordered]@{
    bubbles = @{ Name='吐泡泡'; Expression='normal'; Effect='bubbles'; Line='咕噜咕噜，冒个泡～' }
    hearts  = @{ Name='送你小心心'; Expression='normal'; Effect='hearts'; Line='这颗心给你，接好啦！' }
    stars   = @{ Name='星光闪闪'; Expression='normal'; Effect='stars'; Line='今天也闪闪发光！' }
    sleep   = @{ Name='困意来袭'; Expression='normal'; Effect='sleep'; Line='我就眯一小会儿……' }
  }
  if ($script:Sprites['happy']) { $actions.praise = @{ Name='开心点赞'; Expression='happy'; Effect='stars'; Line='给你点个大大的赞！' } }
  if ($script:Sprites['sad']) { $actions.think = @{ Name='歪头思考'; Expression='sad'; Line='唔，让我想想……' } }
  if ($script:Sprites['sleepy']) { $actions.nap = @{ Name='趴下小睡'; Expression='sleepy'; Effect='sleep'; Line='醒了再陪你玩～' } }
  if ($script:WorkingAtlas) { $actions.write = @{ Name='奋笔疾书'; Expression='working'; Line='这一笔，我记下啦！' } }
  return $actions
}

function Restore-FishClickActions {
  param($Preferences)
  $script:State.FishClickActions = @{}
  if ($Preferences -isnot [pscustomobject]) { return }
  foreach ($file in $script:LookFiles) {
    $key = [IO.Path]::GetFileNameWithoutExtension($file)
    $id = $Preferences.$key
    if ($id -is [string] -and ($id -ceq 'random' -or $script:FishActions.Contains($id))) {
      $script:State.FishClickActions[$key] = $id
    }
  }
}

function Get-FishClickAction {
  $key = [IO.Path]::GetFileNameWithoutExtension($script:LookFiles[$script:LookIndex])
  $id = $script:State.FishClickActions[$key]
  if ($id -and ($id -eq 'random' -or $script:FishActions.Contains($id))) { return $id }
  return 'default'
}

function Stop-FishAction {
  $s = $script:State
  if ($s.FishAction.Line -and $s.Bubble -ceq $s.FishAction.Line) { $s.Bubble = '' }
  $s.FishAction = $null
}

function Start-FishAction {
  param([string]$Id, [long]$Now = [Environment]::TickCount64)
  if ($script:Dragon -or $script:State.Character -eq 'hajimi') { return }
  if ($Id -eq 'random') {
    $Id = $script:FishActions.Keys | Where-Object { $_ -ne $script:State.FishAction.Id } | Get-Random
  }
  $spec = $script:FishActions[$Id]
  if (-not $spec) { return }
  $s = $script:State
  Stop-FishAction
  $s.LastInteraction = Get-Date
  $s.FishAction = @{ Id=$Id; Expression=$spec.Expression; Effect=$spec.Effect; Started=$Now; Duration=3600; Frame=0 }
  # Anchor short lines above the active sprite even for extra-tall looks.
  if ($spec.Expression -eq 'normal') { $s.FishAction.Bounds = $script:SubjectBounds }
  elseif ($spec.Expression -ne 'working') {
    if (-not $spec.Bounds) { $spec.Bounds = [PetArt]::AlphaBounds($script:Sprites[$spec.Expression],8) }
    $s.FishAction.Bounds = $spec.Bounds
  }
  # Keep details, alerts and errors intact when playing a reaction from the menu.
  if (-not (Test-PetBubbleProtected)) {
    $s.FishAction.Line = $spec.Line
    Show-Bubble -Text $spec.Line -Seconds 3.6
  }
}

# Animation and preview share the existing frame clock. The task itself is never changed.
function Update-FishAction {
  param([long]$Now = [Environment]::TickCount64)
  $action = $script:State.FishAction
  if (-not $action) { return }
  $elapsed = [Math]::Max(0L, $Now - $action.Started)
  if ($elapsed -ge $action.Duration) { Stop-FishAction; return }
  if ($action.Effect) { $action.Frame = [int][Math]::Floor($elapsed / 120) }
  elseif ($action.Expression -eq 'working') { $action.Frame = [int][Math]::Floor($elapsed / 160) % 4 }
}

function Select-FishLook {
  param([string]$File)
  if ($script:Dragon -or $script:State.Character -eq 'hajimi') { return }
  if (-not (Set-Look -File $File)) {
    Show-Bubble -Text '这张形象暂时无法加载，已保留原形象' -Seconds 4
    Sync-Frame
    return
  }
  Stop-FishAction
  $s = $script:State
  $s.LastInteraction = Get-Date
  $s.Expression = if ($s.LowBalance) { 'sad' } else { 'normal' }
  if ($s.TaskBusy -or $s.TaskWaiting -or $s.LowBalance -or $s.CompletionUntil -gt [datetime]::UtcNow) {
    $s.FishAction = @{ Id='preview'; Expression='normal'; Started=[Environment]::TickCount64; Duration=3000; Frame=0 }
  }
  Update-FishMenu
  Save-PetPosition
  Sync-Frame -Force
  Write-PetStatus -Force
}

# Decode on the first opening only. Keep a small thumbnail, never an open PNG.
function New-FishThumbnail {
  param([string]$File, [int]$Size)
  $frames = Get-PetLookFramePaths -LookPath $File
  if ($frames.normal) { $File = $frames.normal }
  $src = [Drawing.Bitmap]::FromFile($File)
  $image = $null
  try {
    if ([long]$src.Width * $src.Height -gt 16777216) { throw 'Oversized fish image' }
    $bounds = [PetArt]::AlphaBounds($src, 8)
    $scale = ($Size - 2) / [double][Math]::Max($bounds[2], $bounds[3])
    $w = [Math]::Max(1,[int]($bounds[2]*$scale))
    $h = [Math]::Max(1,[int]($bounds[3]*$scale))
    $rect = [Drawing.Rectangle]::new((($Size-$w)/2),(($Size-$h)/2),$w,$h)
    $image = [Drawing.Bitmap]::new($Size,$Size)
    $g = [Drawing.Graphics]::FromImage($image)
    try {
      $g.InterpolationMode = 'HighQualityBicubic'
      $g.PixelOffsetMode = 'HighQuality'
      $g.DrawImage($src,$rect,$bounds[0],$bounds[1],$bounds[2],$bounds[3],[Drawing.GraphicsUnit]::Pixel)
    } finally { $g.Dispose() }
    return $image
  } catch {
    if ($image) { $image.Dispose() }
    throw
  } finally { $src.Dispose() }
}

function Update-FishMenu {
  $selected = $script:LookFiles[$script:LookIndex]
  foreach ($item in $itemLook.DropDownItems) { $item.Checked = $item.Tag -eq $selected }
  $clickId = Get-FishClickAction
  foreach ($item in $script:FishClickMenu.DropDownItems) {
    $item.Checked = $item.Tag -eq $clickId
    if ($item.Checked) { $script:FishClickMenu.Text = '单击动作 · ' + $item.Text }
  }
}

function Initialize-FishMenus {
  param($Looks, $Actions)
  $Looks.DropDown.ShowCheckMargin = $true
  foreach ($file in $script:LookFiles) {
    $item = $Looks.DropDownItems.Add((Get-FishLookLabel $file))
    $item.Tag = $file
    $item.ImageScaling = 'None'
    $item.Add_Click({ param($sender,$event) Select-FishLook -File $sender.Tag })
  }
  $Looks.Add_DropDownOpening({
    param($sender,$event)
    if ($script:FishIconsLoaded) { return }
    foreach ($item in $sender.DropDownItems) {
      try { $item.Image = New-FishThumbnail -File $item.Tag -Size 36 }
      catch { } # The item remains selectable if its image is temporarily unavailable.
    }
    $script:FishIconsLoaded = $true
  })

  $clicks = [ordered]@{ default='原版问候'; random='随机动作' }
  $hasPoseGroup = $false
  foreach ($id in $script:FishActions.Keys) {
    $action = $script:FishActions[$id]
    if (-not $hasPoseGroup -and $action.Expression -ne 'normal') {
      [void]$Actions.DropDownItems.Add([Windows.Forms.ToolStripSeparator]::new())
      $hasPoseGroup = $true
    }
    $item = $Actions.DropDownItems.Add($action.Name)
    $item.Tag = $id
    $item.Add_Click({
      param($sender,$event)
      Start-FishAction -Id $sender.Tag
      Sync-Frame
      Write-PetStatus
    })
    $clicks[$id] = $action.Name
  }
  [void]$Actions.DropDownItems.Add([Windows.Forms.ToolStripSeparator]::new())
  $script:FishClickMenu = $Actions.DropDownItems.Add('单击动作')
  foreach ($id in $clicks.Keys) {
    $item = $script:FishClickMenu.DropDownItems.Add($clicks[$id])
    $item.Tag = $id
    $item.Add_Click({
      param($sender,$event)
      $key = [IO.Path]::GetFileNameWithoutExtension($script:LookFiles[$script:LookIndex])
      if ($sender.Tag -eq 'default') { $script:State.FishClickActions.Remove($key) }
      else { $script:State.FishClickActions[$key] = $sender.Tag }
      Update-FishMenu
      Save-PetPosition
      Write-PetStatus
    })
  }
  Update-FishMenu
}
