# One modeless panel per pet. Keep the existing menu handlers as the source
# of truth for state changes, preview timing, persistence and query behavior.
function Initialize-PetPanelType {
  if ('PetPanelView' -as [type]) { return }
  $refs = @(
    [Windows.Forms.Form].Assembly.Location
    [Windows.Forms.Message].Assembly.Location
    [Drawing.Bitmap].Assembly.Location
    [Drawing.Point].Assembly.Location
    [ComponentModel.Component].Assembly.Location
    'System.Collections.dll'
    (Get-ChildItem -LiteralPath $PSHOME -Filter 'System.Private.Windows.*.dll').FullName
  )
  Add-Type -Path (Join-Path $PSScriptRoot 'PetPanel.cs') -ReferencedAssemblies $refs
}

function Get-PetPanelBounds {
  param([Drawing.Rectangle]$Work, [Drawing.Rectangle]$Pet, [int]$Dpi=96)
  $ratio = [Math]::Min([Math]::Max(96,$Dpi)/96.0, [Math]::Min(($Work.Width-16)/460.0,($Work.Height-16)/584.0))
  $w = [int](460*$ratio)
  $h = [int](584*$ratio)
  $x = if ($Pet.Left-$Work.Left -ge $w+20 -or $Pet.Left-$Work.Left -gt $Work.Right-$Pet.Right) {
    $Pet.Left - $w - 12
  } else { $Pet.Right + 12 }
  $x = [Math]::Max($Work.Left+8,[Math]::Min([int]$x,$Work.Right-$w-8))
  $y = [Math]::Max($Work.Top+8,[Math]::Min($Pet.Bottom-$h,$Work.Bottom-$h-8))
  return [Drawing.Rectangle]::new($x,$y,$w,$h)
}

function Move-PetPanel {
  $p = $script:PetPanel
  $petBounds = [Drawing.Rectangle]::new($script:BaseX,$script:BaseY,$script:PetSize.Width,$script:PetSize.Height)
  $monitor = [Windows.Forms.Screen]::FromRectangle($petBounds)
  $p.Window.Bounds = Get-PetPanelBounds $monitor.WorkingArea $petBounds $script:Form.DeviceDpi
}

function Get-PanelThumbnail {
  param([string]$Kind,[string]$Id)
  if ($Kind -eq 'dragon' -and $Id -eq 'dynamic') { $Kind='clip'; $Id='idle' }
  $cache = $script:PetPanel.Art
  $key = "$Kind|$Id"
  if ($Kind -eq 'action') { $key += "|$script:LookIndex" }
  if ($Kind -eq 'hajimi-action') {
    $key += '|' + (Get-HajimiActionSet $script:State.HajimiLook)
  } elseif ($Kind -eq 'hajimi' -and $script:JimiPoses[$Id]) {
    $key += '|' + (Get-HajimiIdle $Id)
  }
  if (-not $cache.ContainsKey($key)) {
    try { $cache[$key] = New-PanelArt -Kind $Kind -Id $Id }
    catch {
      $cache[$key] = $null
      Write-PetRuntimeLog -Event 'panel-image-error' -Details @{ kind=$Kind; exception_type=$_.Exception.GetType().Name }
    }
  }
  return $cache[$key]
}

function Clear-PanelThumbnails {
  param($Panel)
  foreach ($bitmap in $Panel.Art.Values) { if ($bitmap) { $bitmap.Dispose() } }
  $Panel.Art.Clear()
}

function Add-PanelGrid {
  param($Options,[string]$Kind,[int]$Columns,[int]$Rows,[int]$Top,[int]$Bottom)
  $p=$script:PetPanel
  $v=$p.View
  $isLook=$Kind -in 'fish','dragon','hajimi'
  $space=$Rows*$Columns
  $pages=[Math]::Max(1,[int][Math]::Ceiling($Options.Count / $space))
  if ($pages -gt 1) {
    if ($p.Page -lt 0) { $p.Page=[int][Math]::Floor($script:LookIndex/$space) }
    $p.Page=[Math]::Min($p.Page,$pages-1)
    $v.Add('previous',$(if($p.Page){'prev'}else{''}),'',18,181,34,28,$false,$null)
    $v.Add('note','',"$($p.Page+1) / $pages",62,181,336,28,$false,$null)
    $v.Add('next',$(if($p.Page+1 -lt $pages){'next'}else{''}),'',408,181,34,28,$false,$null)
    $Top=216
  } else { $p.Page=0 }
  $gap=9
  $width=(424+$gap)/$Columns
  $height=($Bottom-$Top+$gap)/$Rows
  $start=$space*$p.Page
  $count=[Math]::Min($space,$Options.Count-$start)
  for($i=0;$i -lt $count;$i++){
    $entry=$Options[$start+$i]
    $id=[string]$entry.Tag
    $title=$entry.Text
    if($Kind -eq 'fish'){ $title=($title -replace '^\S+\s+','').Replace('&&','&') }
    $pic=Get-PanelThumbnail $Kind $id
    $command=if($isLook){"look-$($start+$i)"}else{"play-$id"}
    $p.Targets[$command]=$entry
    $x=18+[int](($i%$Columns)*$width)
    $y=$Top+[int]([Math]::Floor($i/$Columns)*$height)
    $v.Add($(if($isLook){'look'}else{'action'}),$command,$title,$x,$y,[int]($width-$gap),[int]($height-$gap),$entry.Checked,$pic)
  }
  if($isLook -and $pages -eq 1 -and $count -gt 1 -and $count -lt $space) {
    $x=18+[int](($count%$Columns)*$width)
    $y=$Top+[int]([Math]::Floor($count/$Columns)*$height)
    $v.Add('shuffle','shuffle','随机换一个',$x,$y,(442-$x),[int]($height-$gap),$false,$null)
  }
}

function Add-PanelSettings {
  $p=$script:PetPanel
  $v=$p.View
  foreach ($row in 0,1) {
    $sizes = $itemSettings.DropDownItems[$row]
    $y=192+60*$row
    $v.Add('setting','',$sizes.Text,18,$y,424,52,$false,$null)
    foreach($i in 0..3) {
      $choice=$sizes.DropDownItems[$i]
      $id="$($sizes.Tag)-$($choice.Tag)"
      $p.Targets[$id]=$choice
      $v.Add('percent',$id,$choice.Text,(146+70*$i),($y+10),64,32,$choice.Checked,$null)
    }
  }
  $rows=[ordered]@{ stats=$itemStats; focus=$itemNoActivate; fullscreen=$itemFullscreen; recovery=$itemRecovery }
  $hints=@('在额度牌下方显示用量和输出速度','点击和拖动桌宠时保留原窗口的输入焦点',
    '所在屏幕进入全屏时暂停动画，退出后恢复','低额度恢复至 10% 或以上时提醒一次')
  $i=0
  foreach($key in $rows.Keys) {
    $toggle=$rows[$key]
    $p.Targets[$key]=$toggle
    $v.Add('toggle',$key,($toggle.Text+'|'+$hints[$i]),18,(316+64*$i),424,55,$toggle.Checked,$null)
    $i++
  }
}

function Add-PanelActions {
  $p=$script:PetPanel
  $v=$p.View
  if ($v.Character -eq 'hajimi') {
    $look=$script:State.HajimiLook
    if ($script:JimiPoses[$look]) {
      $groups=$itemHajimiActions.DropDownItems
      $p.Group=[Math]::Min($groups.Count-1,$p.Group)
      $width=429.0/$groups.Count
      for ($i=0;$i -lt $groups.Count;$i++) {
        $v.Add('group',"group-$i",$groups[$i].Text,(18+[int]($width*$i)),184,([int]$width-5),31,($p.Group -eq $i),$null)
      }
      $entries=$groups[$p.Group].DropDownItems
      Add-PanelGrid $entries 'hajimi-action' 4 3 223 522
      $v.Add('choice','play-once','点播一次',18,533,99,34,(-not $p.PinIdle),$null)
      $v.Add('choice','pin-idle','设为待机',124,533,99,34,[bool]$p.PinIdle,$null)
      $idle=Get-HajimiIdle $look
      $note=if ($p.PinIdle) { '点一张图作为待机姿势' } else { '待机 · '+$script:JimiPoses[$look][$idle] }
      $v.Add('note','',$note,226,533,216,34,$false,$null)
      return
    }
    $entries=@($itemHajimiActions.DropDownItems | Where-Object Tag)
    Add-PanelGrid $entries 'hajimi-action' 4 2 191 524
    $note = if ($script:State.HajimiLook -in 'anime','tang') { '点击动作即可播放，结束后恢复原状态' }
            else { '点播时借用原版动作，结束后自动换回当前形象' }
    $v.Add('note','',$note,18,534,424,32,$false,$null)
  } elseif ($v.Character -eq 'dragon') {
    foreach ($i in 0..2) {
      $group=$itemActions.DropDownItems[$i]
      $v.Add('group',"group-$i",$group.Text,(18+143*$i),187,138,31,($p.Group -eq $i),$null)
    }
    $entries=$itemActions.DropDownItems[$p.Group].DropDownItems
    if ($entries.Count -gt 6) { Add-PanelGrid $entries 'clip' 5 3 229 536 }
    else { Add-PanelGrid $entries 'clip' 3 2 229 536 }
    $v.Add('note','','点击动作即可播放，结束后恢复原状态',18,543,424,30,$false,$null)
  } else {
    $entries=@($itemFishActions.DropDownItems | Where-Object Tag)
    Add-PanelGrid $entries 'action' 4 2 192 467
    $v.Add('note','','点播一次不会修改单击动作',18,474,424,30,$false,$null)
  }
}

function Add-PanelBindings {
  $p=$script:PetPanel
  $v=$p.View
  $v.Add('note','',('为「'+$v.Headline+'」选择单击时播放的动作'),18,187,424,36,$false,$null)
  $i=0
  foreach($choice in $script:FishClickMenu.DropDownItems) {
    $cmd='bind-'+$choice.Tag
    $p.Targets[$cmd]=$choice
    $v.Add('choice',$cmd,$choice.Text,(18+217*($i%2)),(231+55*[Math]::Floor($i/2)),207,46,$choice.Checked,$null)
    $i++
  }
  $v.Add('group','back-actions','返回动作',18,519,424,43,$true,$null)
}

function Add-PanelCharacters {
  $p=$script:PetPanel
  $buttons=[ordered]@{ fish=$itemFish }
  if ($script:BailongClips) { $buttons.dragon=$itemDragon }
  if ($script:HajimiLooks.Count) { $buttons.hajimi=$itemHajimi }
  # Keep the same inset and two-pixel gap for one, two or three characters.
  $i=0
  foreach($id in $buttons.Keys) {
    $left=[int](236*$i/$buttons.Count)
    $i++
    $right=[int](236*$i/$buttons.Count)
    $p.Targets[$id]=$buttons[$id]
    $p.View.Add('switch',$id,$buttons[$id].Text,(151+$left),70,($right-$left-2),32,($p.View.Character -eq $id),$null)
  }
}

function Update-PetPanel {
  $p=$script:PetPanel
  if (-not $p -or $p.Applying) {return}
  try {
    $s=$script:State
    $v=$p.View
    $oldCharacter=$v.Character
    $v.Character=if ($script:Dragon) {'dragon'} elseif ($s.Character -eq 'hajimi') {'hajimi'} else {'fish'}
    if ($oldCharacter -ne $v.Character -or $p.HajimiLook -ne $s.HajimiLook) {
      $p.PinIdle=$false
      $p.Group=0
      $p.HajimiLook=$s.HajimiLook
    }
    if ($p.Tab -ne 'actions') { $p.PinIdle=$false }
    if ($v.Character -ne 'fish' -and $p.Tab -eq 'bindings') { $p.Tab='looks' }
    $status=if($s.TaskWaiting){'等你回复'}elseif($s.TaskBusy){'工作中'}else{'待机中'}
    if($v.Status -ne $status) { $v.Status=$status; $v.Invalidate() }
    $p.Window.NoActivate=$s.NoActivate
    $key=@($v.Character,$s.HajimiLook,$s.BailongLook,$s.SmartLooks,$script:LookIndex,$script:FishClickMenu.Text,
      $s.BodyPercent,$s.BadgePercent,$s.NoActivate,$s.ShowStats,$s.AutoHideFullscreen,$s.NotifyRecovery,
      $p.Tab,$p.Group,$p.Page,$p.PinIdle,$s.HajimiIdle.jimiq,$s.HajimiIdle.jimistd) -join '|'
    if($p.Key -ceq $key){ return }
    $v.ResetItems()
    $v.Hero=$null
    if ($p.Art.Count -gt 60) { Clear-PanelThumbnails $p }
    $p.Targets=@{ smart=$itemSmartLooks }
    if ($v.Character -eq 'hajimi') {
      $p.Looks=@($itemHajimiLook.DropDownItems | Where-Object Tag)
      $v.Headline=$script:HajimiLooks[$s.HajimiLook]
      $v.Hero=Get-PanelThumbnail 'hajimi' $s.HajimiLook
    } elseif ($v.Character -eq 'dragon') {
      $p.Looks=@($itemBailongLook.DropDownItems | Where-Object Tag)
      $v.Headline=if ($s.BailongLook -eq 'dynamic') {'原版动态'} else { $script:BailongLooks[$s.BailongLook].Name }
      $v.Hero=Get-PanelThumbnail 'dragon' $s.BailongLook
    } else {
      $p.Looks=@($itemLook.DropDownItems)
      $current=$p.Looks[$script:LookIndex]
      $v.Headline=($current.Text -replace '^\S+\s+','').Replace('&&','&')
      $v.Hero=Get-PanelThumbnail 'fish' $current.Tag
    }
    $v.Add('close','close','',414,13,30,30,$false,$null)
    Add-PanelCharacters
    $v.Add('tab','looks','形象',8,124,148,51,($p.Tab -eq 'looks'),$null)
    $v.Add('tab','actions','动作',156,124,148,51,($p.Tab -in 'actions','bindings'),$null)
    $v.Add('tab','settings','设置',304,124,148,51,($p.Tab -eq 'settings'),$null)

    switch ($p.Tab) {
      'settings' { Add-PanelSettings }
      'actions' { Add-PanelActions }
      'bindings' { Add-PanelBindings }
      'looks' {
        if ($v.Character -eq 'hajimi') {
          $cols=if ($p.Looks.Count -ge 8) { 5 } else { 4 }
          Add-PanelGrid $p.Looks 'hajimi' $cols 2 191 524
          $hint=if ($script:JimiPoses[$s.HajimiLook]) { '在「动作」中可以为这款形象设置待机姿势' }
                else { '切换角色时会保留选中的形象' }
          $v.Add('note','',$hint,18,534,424,32,$false,$null)
        } elseif ($v.Character -eq 'dragon') {
          Add-PanelGrid $p.Looks 'dragon' 3 2 191 500
          if ($script:BailongLooks.Count) {
            $v.Add('toggle','smart','智能表情|根据任务、闲置时间和额度临时切换',18,513,424,54,$s.SmartLooks,$null)
          } else { $v.Add('note','','当前使用白龙原版动画',18,517,424,40,$false,$null) }
        } else { Add-PanelGrid $p.Looks 'fish' 5 3 191 500 }
      }
    }
    if($v.Character -eq 'fish' -and $p.Tab -in 'actions','looks') {
      $v.Add('bind','bindings',($script:FishClickMenu.Text+'|只对当前大肥鱼形象生效'),18,513,424,54,$false,$null)
    }
    $p.Key=$key
    $v.Invalidate()
  } catch { Stop-PanelOnError $_ }
}

function Invoke-PetPanelCommand {
  param([string]$Command)
  $p=$script:PetPanel
  if(-not $p -or $p.Applying){ return }
  $p.Applying=$true
  try {
    if ($Command -eq 'close') { $p.Window.Close(); return }
    if ($Command -eq 'back-actions') { $Command='actions' }
    if ($Command -in 'looks','actions','settings','bindings') {
      $p.Tab=$Command
      $p.Page=-1
    } elseif ($Command -eq 'prev') { $p.Page-- }
    elseif ($Command -eq 'next') { $p.Page++ }
    elseif ($Command -match '^group-([012])$') { $p.Group=[int]$Matches[1] }
    elseif ($Command -eq 'pin-idle') { $p.PinIdle=$true }
    elseif ($Command -eq 'play-once') { $p.PinIdle=$false }
    elseif ($p.PinIdle -and $Command -like 'play-*' -and $p.Targets.ContainsKey($Command)) {
      $p.PinIdle=$false
      Set-HajimiIdle $p.Targets[$Command].Tag
    }
    elseif ($Command -eq 'shuffle') {
      $other=$p.Looks | Where-Object { -not $_.Checked } | Get-Random
      if($other){ $other.PerformClick() }
    } elseif ($p.Targets.ContainsKey($Command)) {
      $p.Targets[$Command].PerformClick()
      if ($Command -like 'bind-*') { $p.Tab='actions' }
      if ($Command -in 'fish','dragon','hajimi') { $p.Page=-1 }
    }
  } catch { Stop-PanelOnError $_ }
  finally { $p.Applying=$false }
  Update-PetPanel
}

function Close-PetPanel {
  $p=$script:PetPanel
  if (-not $p) {return}
  $script:PetPanel=$null
  if ($p.Window -and -not $p.Window.IsDisposed) { $p.Window.Dispose() }
  Clear-PanelThumbnails $p
}

function Stop-PanelOnError {
  param($Failure)
  Write-PetRuntimeLog -Event 'panel-error' -Details @{ exception_type=$Failure.Exception.GetType().Name; line=$Failure.InvocationInfo.ScriptLineNumber }
  Close-PetPanel
  if(-not (Test-PetBubbleProtected)) { Show-Bubble -Text '面板暂时无法打开，仍可使用右键菜单。' -Seconds 4 }
}

function New-PetPanel {
  Initialize-PetPanelType
  $script:PetPanel=$p=@{ Window=[BalancePetForm]::new(); Tab='looks'; Group=0; Page=-1; Art=@{} }
  $win=$p.Window
  $win.Text='桌宠面板'
  $win.FormBorderStyle='None'
  $win.StartPosition='Manual'
  $win.ShowInTaskbar=$false
  $win.TopMost=$true
  $win.NoActivate=$script:State.NoActivate
  $win.KeyPreview=$true
  $win.AutoScaleMode='None'
  $p.View=[PetPanelView]::new()
  $win.Controls.Add($p.View)
  $p.View.Add_Chosen({param($sender,$event) Invoke-PetPanelCommand $sender.Command})
  $win.Add_KeyDown({
    param($sender,$event)
    if ($script:PetPanel -and $script:PetPanel.View.HandleKey($event.KeyData)) { $event.SuppressKeyPress=$true }
  })
  $win.Add_FormClosed({
    param($sender,$event)
    if ($script:PetPanel -and $sender -eq $script:PetPanel.Window) {
      Clear-PanelThumbnails $script:PetPanel
      $script:PetPanel=$null
    }
  })
  Move-PetPanel
  Update-PetPanel
}

function Show-PetPanel {
  try {
    if ($script:State.FullscreenHidden) { return }
    if (-not $script:PetPanel) { New-PetPanel }
    if (-not $script:PetPanel) { return }
    $win=$script:PetPanel.Window
    Move-PetPanel
    if (-not $win.Visible) {
      [PetPanelView]::TryRoundWindow($win.Handle)
      $win.Show()
    }
    Update-PetPanel
  } catch { Stop-PanelOnError $_ }
}
