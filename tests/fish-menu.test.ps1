# Exercise real WinForms menu handlers without starting a window, network request or timer.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$pet = Join-Path $PSScriptRoot '..\pet'
. (Join-Path $pet 'sprite-frames.ps1')
. (Join-Path $pet 'fish.ps1')
. (Join-Path $pet 'fish-effects.ps1')
function Assert-Fish($ok,[string]$message) { if (-not $ok) { throw $message } }
$src = [IO.File]::ReadAllText((Join-Path $pet 'balance-pet.ps1'))
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseInput($src,[ref]$tokens,[ref]$errors)
Assert-Fish (-not $errors.Count) 'Pet parse failed'
foreach ($name in 'Get-RenderedExpression','Get-WorkingFrame','Save-PetPosition','Get-SavedState','Show-Bubble',
    'Set-Look','Import-Bitmap','Complete-PetDrag') {
  $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
  . ([scriptblock]::Create($fn.Extent.Text))
}
$code=[regex]::Match($src,'(?s)\$artCode = @''\r?\n(.*?)\r?\n''@')
Add-Type -TypeDefinition $code.Groups[1].Value -ReferencedAssemblies @(
  [Drawing.Bitmap].Assembly.Location,[Drawing.Rectangle].Assembly.Location)
function Update-PetDrag {}
function Sync-Frame {}
function Write-PetStatus {}
function Update-Balance { $script:Queries++ }
$script:Queries=0
$script:StateFile=Join-Path ([IO.Path]::GetTempPath()) ('pet-fish-'+[guid]::NewGuid().ToString('N')+'.json')
$script:Form=@{Capture=$false}
$script:State=@{ Expression='normal'; Character='fish'; FishClickActions=@{}; BailongLook='daze'
  BadgeBounds=[Drawing.Rectangle]::Empty; CompletionUntil=[datetime]::MinValue }
$assets=Join-Path $pet 'assets'
$script:LookFiles=@(Get-PetLookFiles $assets)
$script:LookIndex=0
$script:Sprites=@{}
$script:WorkingAtlas=$true
$script:BaseX=20; $script:BaseY=30
$menu=[Windows.Forms.ContextMenuStrip]::new()
$itemLook=$menu.Items.Add('Looks')
$actions=$menu.Items.Add('Actions')
try {
  foreach ($id in 'happy','sad','sleepy') {
    $script:Sprites[$id]=Import-Bitmap (Join-Path $assets "pet-$id.png")
  }
  $script:FishActions=Get-FishActions
  Initialize-FishMenus $itemLook $actions
  Assert-Fish ($itemLook.DropDownItems.Count -eq $script:LookFiles.Count) 'Not all appearances are reachable'
  $opening=[Windows.Forms.ToolStripDropDownItem].GetMethod('OnDropDownShow',[Reflection.BindingFlags]'Instance,NonPublic')
  $opening.Invoke($itemLook,@([EventArgs]::Empty))
  $buttons=@($actions.DropDownItems | Where-Object Tag)
  Assert-Fish ($buttons.Count -eq 8) 'Action menu incomplete'
  foreach ($button in $itemLook.DropDownItems) {
    $button.PerformClick()
    Assert-Fish ($button.Checked -and $button.Image.Width -eq 36 -and
        $script:LookFiles[$script:LookIndex] -eq $button.Tag -and (Get-SavedState).Look -eq $button.Tag) 'Look/thumbnail mismatch'
    foreach ($b in $buttons) {
      $b.PerformClick()
      $a=$script:State.FishAction
      Assert-Fish ($a.Id -eq $b.Tag -and -not $script:State.TaskBusy) 'Selected a different action or created a task'
      Update-FishAction ($a.Started+480)
      if ($a.Expression -eq 'working') { Assert-Fish ((Get-WorkingFrame) -eq 3) 'Writing not advancing while idle' }
      if ($a.Effect) {
        $bmp=[Drawing.Bitmap]::new(340,562)
        $g=[Drawing.Graphics]::FromImage($bmp)
        try {
          Draw-FishAccent $g $a.Effect $a.Frame $a.Bounds
          $bounds=[PetArt]::AlphaBounds($bmp,8,$true)
          Assert-Fish ($bounds[1] -ge 170 -and ($bounds[1]+$bounds[3]) -le 484) 'Effect spills outside body'
        } finally { $g.Dispose(); $bmp.Dispose() }
      }
      Update-FishAction ($a.Started+3600)
      Assert-Fish (-not $script:State.FishAction -and (Get-RenderedExpression) -eq 'normal' -and $button.Checked) 'Action did not restore look'
    }
  }
  Assert-Fish (-not $script:Queries) 'Menu actions made requests'
  $itemLook.DropDownItems[0].PerformClick()
  ($script:FishClickMenu.DropDownItems | Where-Object Tag -eq 'hearts').PerformClick()
  $itemLook.DropDownItems[1].PerformClick()
  Assert-Fish ((Get-FishClickAction) -eq 'default') 'Click preference leaked across looks'
  ($script:FishClickMenu.DropDownItems | Where-Object Tag -eq 'random').PerformClick()
  $saved=Get-SavedState
  Restore-FishClickActions $saved.FishClickActions
  Assert-Fish ((Get-FishClickAction) -eq 'random' -and $saved.BailongLook -eq 'daze') 'Preferences lost after reload'
  $script:State.TaskBusy=$true
  $itemLook.DropDownItems[0].PerformClick()
  Assert-Fish ((Get-RenderedExpression) -eq 'normal' -and (Get-FishClickAction) -eq 'hearts') 'Work blocked look preview'
  Update-FishAction ($script:State.FishAction.Started+3000)
  Assert-Fish ((Get-RenderedExpression) -eq 'working') 'Work failed to resume'
  $script:Drag=@{Active=$true; Moved=$false; Offset=[Drawing.Point]::new(32,30)}
  Complete-PetDrag -ReleasePoint $script:Drag.Offset
  Assert-Fish ($script:State.FishAction.Id -eq 'hearts' -and $script:Queries -eq 1) 'Click should play and refresh exactly once'
  $script:State.TaskWaiting=$true
  Update-FishAction ($script:State.FishAction.Started+3600)
  Assert-Fish ((Get-RenderedExpression) -eq 'waiting') 'Missed pending prompt'
  $script:State.TaskBusy=$script:State.TaskWaiting=$false
  Show-Bubble -Text 'detail' -AccountDetails
  Start-FishAction 'random'
  Assert-Fish ($script:State.FishAction -and $script:State.AccountDetailOpen -and $script:State.Bubble -eq 'detail') 'Action replaced details'
  Stop-FishAction
  $oldSprite=$script:Sprites.base
  $script:LookFiles+=$script:StateFile
  Assert-Fish (-not (Set-Look $script:StateFile) -and [object]::ReferenceEquals($oldSprite,$script:Sprites.base) -and
      $oldSprite.Width -gt 0) 'Bad image discarded previous sprites'
  'PASS: direct look menu, thumbnails, per-look clicks, actions, effects, task preview, persistence and broken asset fallback'
} finally {
  foreach ($item in $itemLook.DropDownItems) { if ($item.Image) { $item.Image.Dispose() } }
  $menu.Dispose()
  foreach ($image in $script:Sprites.Values) { $image.Dispose() }
  [IO.File]::Delete($script:StateFile)
}
