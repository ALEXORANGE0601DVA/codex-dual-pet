# No visible windows, real account requests, state writes or task scans.
$ErrorActionPreference='Stop'
$pet=Join-Path $PSScriptRoot '..\pet'
$source=[IO.File]::ReadAllText((Join-Path $pet 'balance-pet.ps1'))
foreach($name in 'sprite-frames','fish','fish-effects','bailong','hajimi','window-interaction','panel-art','pet-panel'){
  . (Join-Path $pet "$name.ps1")
}
function Assert-Panel($Pass,[string]$Reason){ if (-not $Pass){ throw $Reason } }
function Update-Balance { throw 'Panel must not request account data' }
function Write-PetStatus { if ($script:PetPanel) { Update-PetPanel } }
function Save-PetPosition { $script:saves++ }
function Write-PetRuntimeLog { param($Event) throw $Event }
function Clear-WorkingFrameCache {}
function Update-PetUsage {}
function Update-StatsText {}
function Sync-Frame {}
function Set-PetSize { Save-PetPosition }
function Stop-PanelOnError { param($Failure) throw $Failure }

# Use the production menu and its click callbacks, but never run the launcher or timers.
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$tokens,[ref]$errors)
Assert-Panel (-not $errors.Count) 'Syntax error'
foreach($name in 'Import-Bitmap','Set-Look','Draw-FishSprite','Draw-ExpressionEffect','Show-Bubble','Set-PetCharacter','Update-CharacterMenu'){
  $fn=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
  . ([scriptblock]::Create($fn.Extent.Text))
}
$art=[regex]::Match($source,'(?s)\$artCode = @''\r?\n(.*?)\r?\n''@').Groups[1].Value
Add-Type -TypeDefinition $art -ReferencedAssemblies @([Drawing.Bitmap].Assembly.Location,[Drawing.Rectangle].Assembly.Location)
$script:AssetDir=Join-Path $pet 'assets'
$script:CanvasW=340; $script:SpriteW=320; $script:SpriteH=400; $script:SpriteX=10; $script:SpriteY=84
$script:BaseX=40; $script:BaseY=40; $script:PetSize=[Drawing.Size]::new(340,562)
$script:State=@{ Character='fish'; BailongLook='dynamic'; HajimiLook='anime'; HajimiIdle=@{}; NoActivate=$true; ShowStats=$true
  BodyPercent=100; BadgePercent=100; FishClickActions=@{} }
$script:Form=[BalancePetForm]::new()
$script:BailongClips=Get-BailongLibrary
$script:BailongLooks=Get-BailongLooks
$script:HajimiLooks=Get-HajimiLooks
$script:saves=0
function Invoke-TestButton([string]$Id) {
  $v=$script:PetPanel.View
  $r=$v.Area($Id)
  Assert-Panel (-not $r.IsEmpty) "Missing button $Id"
  $px=[int](($r.X+$r.Width/2)*$v.Width/460)
  $py=[int](($r.Y+$r.Height/2)*$v.Height/584)
  $hit=$v.Hit([Drawing.Point]::new($px,$py))
  Assert-Panel ($hit -eq $Id) "Hit $hit instead of $Id"
  $v.Choose($hit)
}
function Test-HajimiButtons($Skin,$ActionSkin,$Buttons) {
  $options=@($Buttons | Where-Object Tag)
  Assert-Panel ($options.Count -gt 0) "Empty action group for $Skin"
  foreach ($option in $options) {
    $id=$option.Tag
    Assert-Panel ($panel.Art["hajimi-action|$id|$ActionSkin"]) "Missing thumbnail for $Skin $id"
    Invoke-TestButton "play-$id"
    Assert-Panel ($script:State.HajimiAction.Id -eq $id -and $script:State.HajimiLook -eq $Skin) "Hajimi action mismatch $Skin $id"
  }
}
try {
  $start=$source.IndexOf('$script:Sprites = @{}')
  $end=$source.IndexOf('$script:Color = @{',$start)
  . ([scriptblock]::Create($source.Substring($start,$end-$start)))
  $start=$source.IndexOf('$menu = New-Object System.Windows.Forms.ContextMenuStrip')
  $end=$source.IndexOf('Connect-PetContextMenu -Form',$start)
  . ([scriptblock]::Create($source.Substring($start,$end-$start)))
  Update-CharacterMenu
  Assert-Panel (-not ('PetPanelView' -as [type])) 'Panel loaded on startup'
  New-PetPanel
  $panel=$script:PetPanel
  $null=$panel.Window.Handle
  $v=$panel.View
  Assert-Panel ($panel.Window.NoActivate -and -not $script:saves) 'Opening changed focus preference or saved state'
  $characters=@('fish')
  if($script:BailongClips){ $characters+='dragon' }
  if($script:HajimiLooks.Count){ $characters+='hajimi' }
  $edge=149
  foreach($id in $characters){
    $r=$v.Area($id)
    Assert-Panel ($r.Left -eq $edge+2 -and $r.Width -ge 76) "Overlapping or missing selector $id"
    $edge=$r.Right
  }
  Assert-Panel ($edge -eq 385) 'Character selector did not use the header width'
  foreach($dpi in 96,120,144,192){
    $work=[Drawing.Rectangle]::new(-1280,0,1280,720)
    $rect=Get-PetPanelBounds $work ([Drawing.Rectangle]::new(-1220,450,340,562)) $dpi
    Assert-Panel ($work.Contains($rect)) 'Panel fell outside negative-coordinate monitor'
    $panel.Window.Bounds=$rect
    $panel.Window.PerformLayout()
    Invoke-TestButton 'look-1'
    $image=[Drawing.Bitmap]::new($v.Width,$v.Height)
    try {
      $v.DrawToBitmap($image,[Drawing.Rectangle]::new(0,0,$v.Width,$v.Height))
      Assert-Panel ($image.GetPixel(4,10).ToArgb() -ne $image.GetPixel(4,$v.Height-10).ToArgb()) 'Blank render'
    } finally {$image.Dispose()}
  }
  $first=$v.Hero
  Invoke-TestButton 'actions'
  Invoke-TestButton 'play-stars'
  Invoke-TestButton 'play-hearts'
  Assert-Panel ($script:State.FishAction.Id -eq 'hearts' -and -not $script:State.TaskBusy) 'Repeated playback changed tasks'
  Invoke-TestButton 'bindings'
  Assert-Panel ($v.Area('back-actions').Top -gt $v.Area('actions').Bottom) 'Back and Actions must have distinct targets'
  $null=$v.HandleKey([Windows.Forms.Keys]::Shift -bor [Windows.Forms.Keys]::Tab)
  $null=$v.HandleKey([Windows.Forms.Keys]::Enter)
  Assert-Panel ($v.Command -eq 'back-actions' -and $panel.Tab -eq 'actions') 'Keyboard navigation did not reach Back'
  Invoke-TestButton 'bindings'
  Invoke-TestButton 'back-actions'
  Assert-Panel ($panel.Tab -eq 'actions') 'Back did not return to actions'
  Invoke-TestButton 'bindings'
  Invoke-TestButton 'bind-bubbles'
  Assert-Panel ((Get-FishClickAction) -eq 'bubbles') 'Click binding did not persist'
  Invoke-TestButton 'looks'
  Assert-Panel ([object]::ReferenceEquals($first,$v.Hero)) 'Recached same art'
  Invoke-TestButton 'shuffle'
  Assert-Panel ($script:LookIndex -ne 1 -and (Get-FishClickAction) -eq 'default') 'Random selection repeated or leaked a binding'
  $itemLook.DropDownItems[1].PerformClick()
  Assert-Panel ($v.Headline -eq '无语凝视') 'Legacy menu out of sync'
  if ($script:BailongClips) {
    $script:State.Bubble='额度快用完了：5h 9%'
    Invoke-TestButton 'dragon'
    Invoke-TestButton 'actions'
    foreach($i in 0,1,2) {
      Invoke-TestButton "group-$i"
      $group=$itemActions.DropDownItems[$i]
      foreach($button in $group.DropDownItems) {
        Invoke-TestButton ('play-'+$button.Tag)
        Assert-Panel ($script:Dragon.Pending -eq $button.Tag) 'Wrong animation'
      }
    }
    Assert-Panel ($script:State.Bubble -eq '额度快用完了：5h 9%') 'Switch or action hid alert'
    Invoke-TestButton 'looks'
    if ($script:BailongLooks.Count) {
      Invoke-TestButton 'look-1'
      Invoke-TestButton 'smart'
      Assert-Panel ($script:State.SmartLooks -and $script:State.BailongLook -ne 'dynamic') 'Smart look not applied'
    }
    Invoke-TestButton 'fish'
  }
  if ($script:HajimiLooks.Count) {
    Invoke-TestButton 'bindings'
    $script:State.Bubble='额度快用完了：5h 9%'
    Invoke-TestButton 'hajimi'
    Assert-Panel ($v.Character -eq 'hajimi' -and $panel.Tab -eq 'looks' -and $v.Area('bindings').IsEmpty) 'Hajimi inherited fish bindings'
    Assert-Panel ($panel.Looks.Count -eq $script:HajimiLooks.Count -and $v.Hero) 'Hajimi art or looks missing'
    $skinIds=@($script:HajimiLooks.Keys)
    for($i=0; $i -lt $skinIds.Count; $i++) {
      $skin=$skinIds[$i]
      Invoke-TestButton "look-$i"
      Assert-Panel ($script:State.HajimiLook -eq $skin -and $v.Headline -eq $script:HajimiLooks[$skin] -and $v.Hero) "Wrong Hajimi look $skin"
    }
    if ($skinIds.Count -gt 1) {
      Invoke-TestButton 'shuffle'
      Assert-Panel ($script:State.HajimiLook -ne $skinIds[-1]) 'Hajimi shuffle repeated'
    }
    # Switch back to the original action grid after testing any grouped skins.
    $grouped=@($skinIds | Where-Object { $_ -in 'jimiq','jimistd' })
    foreach ($skin in $grouped) {
      Invoke-TestButton ('look-'+[array]::IndexOf($skinIds,$skin))
      Invoke-TestButton 'actions'
      Assert-Panel ($v.Area('bindings').IsEmpty -and (Get-HajimiIdle $skin) -eq 'sit') "Inherited a binding or idle pose for $skin"
      foreach ($i in 0,1,2) {
        Invoke-TestButton "group-$i"
        Test-HajimiButtons $skin $skin $itemHajimiActions.DropDownItems[$i].DropDownItems
      }
      Assert-Panel ((Get-HajimiIdle $skin) -eq 'sit') "Preview changed idle for $skin"
      Invoke-TestButton 'group-1'
      Invoke-TestButton 'pin-idle'
      Invoke-TestButton 'play-write'
      Assert-Panel ((Get-HajimiIdle $skin) -eq 'write') "Idle selection failed for $skin"
      Invoke-TestButton 'play-read'
      Assert-Panel ((Get-HajimiIdle $skin) -eq 'write' -and $script:State.HajimiAction.Id -eq 'read') "Pin mode did not reset for $skin"
      Invoke-TestButton 'looks'
    }
    foreach ($skin in $skinIds | Where-Object { $_ -notin $grouped }) {
      $actionSkin = if ($skin -eq 'tang') { 'tang' } else { 'anime' }
      Invoke-TestButton ('look-'+[array]::IndexOf($skinIds,$skin))
      Invoke-TestButton 'actions'
      Assert-Panel ($v.Area('bindings').IsEmpty -and $v.Area('group-0').IsEmpty -and $v.Area('pin-idle').IsEmpty) 'Other character actions leaked'
      Test-HajimiButtons $skin $actionSkin $itemHajimiActions.DropDownItems
      Invoke-TestButton 'looks'
    }
    Assert-Panel ($script:State.Bubble -eq '额度快用完了：5h 9%') 'Hajimi hid the current alert'
    Invoke-TestButton 'fish'
    Assert-Panel ($v.Headline -eq '无语凝视' -and (Get-FishClickAction) -eq 'bubbles') 'Hajimi changed the saved fish'
    Invoke-TestButton 'hajimi'
    Assert-Panel ($script:State.HajimiLook -eq $skin -and $v.Headline -eq $script:HajimiLooks[$skin]) 'Hajimi look was not restored'
    Invoke-TestButton 'fish'
  }
  Invoke-TestButton 'settings'
  Invoke-TestButton 'BadgePercent-85'
  Invoke-TestButton 'BodyPercent-120'
  foreach($key in 'focus','stats','recovery','fullscreen'){ Invoke-TestButton $key }
  Assert-Panel ($script:State.BodyPercent -eq 120 -and $script:State.BadgePercent -eq 85 -and
      -not $script:State.ShowStats -and $script:State.NotifyRecovery -and $script:State.AutoHideFullscreen -and
      -not $script:State.NoActivate -and -not $panel.Window.NoActivate) 'Settings out of sync'
  Invoke-TestButton 'close'
  Assert-Panel (-not $script:PetPanel -and $v.IsDisposed -and $panel.Art.Count -eq 0) 'View or thumbnails leaked'
  'PASS: on-demand WinForms panel, render and hit tests, negative screen, menu sync, shortcuts, settings and disposal'
} finally {
  Close-PetPanel
  Close-BailongPlayer
  Close-HajimiPlayer
  if ($menu){$menu.Dispose()}
  $script:Form.Dispose()
  foreach ($image in $script:Sprites.Values) { $image.Dispose() }
  if ($script:WorkingAtlas) { $script:WorkingAtlas.Dispose() }
}
