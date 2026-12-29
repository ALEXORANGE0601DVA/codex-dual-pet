param(
  [string]$TestRoot = (Join-Path ([System.IO.Path]::GetTempPath()) 'codex-balance-pet-window-tests')
)

$ErrorActionPreference = 'Stop'
$interactionTestRepo = Split-Path $PSScriptRoot -Parent
. (Join-Path $interactionTestRepo 'pet\window-interaction.ps1')

function Assert-InteractionTest {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw $Message }
}

$primaryBounds = [Drawing.Rectangle]::new(0, 0, 1920, 1080)
$secondaryBounds = [Drawing.Rectangle]::new(-1280, 0, 1280, 1024)
$visiblePet = [Drawing.Rectangle]::new(-500, 100, 340, 478)
Assert-InteractionTest (Test-PetOnScreen $visiblePet @($primaryBounds, $secondaryBounds)) 'A pet on a left-hand monitor must stay there.'
Assert-InteractionTest (-not (Test-PetOnScreen $visiblePet @($primaryBounds))) 'An unplugged monitor must leave the pet off screen.'
$partialPet = [Drawing.Rectangle]::new(1919, 100, 340, 478)
Assert-InteractionTest (-not (Test-PetOnScreen $partialPet @($primaryBounds))) 'One pixel is not enough to drag the pet back.'
$partialPet.X = 1840
Assert-InteractionTest (Test-PetOnScreen $partialPet @($primaryBounds)) 'A partially visible pet must keep its chosen position.'
$corner = Get-PetCornerPosition ([Drawing.Rectangle]::new(0, 0, 1920, 1040)) ([Drawing.Size]::new(340, 562))
Assert-InteractionTest ($corner.X -eq 1540 -and $corner.Y -eq 438) 'The reset position must leave a margin to the work area edges.'
$smallCorner = Get-PetCornerPosition ([Drawing.Rectangle]::new(30, 40, 320, 500)) ([Drawing.Size]::new(340, 562))
Assert-InteractionTest ($smallCorner.X -eq 30 -and $smallCorner.Y -eq 40) 'A small display must keep the top-left corner visible.'

# Check both sides, multiple monitors and a narrow work area without a real display change.
$menuSize = [Drawing.Size]::new(200, 340)
$menuLeft = [BalancePetForm]::MenuOrigin($secondaryBounds, $visiblePet, [Drawing.Point]::new(-190, 520), $menuSize)
Assert-InteractionTest ($menuLeft.X + $menuSize.Width -le $visiblePet.Left -and
  $secondaryBounds.Contains([Drawing.Rectangle]::new($menuLeft, $menuSize))) 'Menu must fit to the left on a negative-coordinate screen.'
$menuRight = [BalancePetForm]::MenuOrigin($primaryBounds, [Drawing.Rectangle]::new(0, 40, 340, 478),
  [Drawing.Point]::new(10, 120), $menuSize)
Assert-InteractionTest ($menuRight.X -ge 340 -and $menuRight.Y -eq 120) 'Menu must fit on the right when the left edge is blocked.'
$narrowWork = [Drawing.Rectangle]::new(40, 30, 420, 500)
$menuNarrow = [BalancePetForm]::MenuOrigin($narrowWork, [Drawing.Rectangle]::new(50, 40, 340, 478),
  [Drawing.Point]::new(380, 510), $menuSize)
Assert-InteractionTest ($narrowWork.Contains([Drawing.Rectangle]::new($menuNarrow, $menuSize))) 'A menu may overlap the pet but must stay in the work area.'

# Import only the selected functions. Do not execute the pet, account discovery,
# session monitoring, timers, status-file writes or account requests.
$interactionTestTokens = $null
$interactionTestErrors = $null
$interactionTestAst = [System.Management.Automation.Language.Parser]::ParseFile(
  (Join-Path $interactionTestRepo 'pet\balance-pet.ps1'),
  [ref]$interactionTestTokens, [ref]$interactionTestErrors)
Assert-InteractionTest ($interactionTestErrors.Count -eq 0) 'The pet script has a syntax error.'
foreach ($interactionTestFunctionName in 'Get-SavedState', 'Save-PetPosition', 'Get-AccountDetailText', 'Get-RenderedBubble',
    'Set-PetFullscreen', 'Update-PetPace') {
  $interactionTestFunction = $interactionTestAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
      $node.Name -eq $interactionTestFunctionName
  }, $true)
  Assert-InteractionTest ($null -ne $interactionTestFunction) "Missing state function: $interactionTestFunctionName"
  . ([scriptblock]::Create($interactionTestFunction.Extent.Text))
}

$interactionTestDirectory = Join-Path ([System.IO.Path]::GetFullPath($TestRoot)) ([guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($interactionTestDirectory)
$script:StateFile = Join-Path $interactionTestDirectory 'pet-state.json'
[System.IO.File]::WriteAllText($script:StateFile, '{"x":17,"y":23,"look":"fixture","stats":false}')
$legacyState = Get-SavedState
Assert-InteractionTest ($legacyState.Character -eq 'fish') 'Legacy preferences should keep the fish.'
Assert-InteractionTest ($legacyState.BodyPercent -eq 100 -and $legacyState.BadgePercent -eq 100 -and
    -not ($legacyState.SmartLooks -or $legacyState.AutoHideFullscreen -or $legacyState.NotifyRecovery)) 'Legacy settings changed.'
Assert-InteractionTest ($legacyState.NoActivate -eq $true) 'Legacy state should default to no activation.'
Assert-InteractionTest ($legacyState.X -eq 17 -and $legacyState.Y -eq 23 -and -not $legacyState.Stats) 'Legacy state fields changed.'
[System.IO.File]::WriteAllText($script:StateFile, '{"x":17,"y":23,"noActivate":"false"}')
Assert-InteractionTest ((Get-SavedState).NoActivate -eq $true) 'Malformed activation preference should use the safe default.'
$script:BaseX = 37
$script:BaseY = 41
$script:LookFiles = @('fixture')
$script:LookIndex = 0
$script:State = @{ ShowStats = $true; NoActivate = $false }
Save-PetPosition
$disabledState = Get-SavedState
Assert-InteractionTest (-not $disabledState.NoActivate) 'A disabled preference did not survive saving.'
Assert-InteractionTest ($disabledState.X -eq 37 -and $disabledState.Y -eq 41 -and $disabledState.Look -ceq 'fixture' -and $disabledState.Stats) 'Saving the preference changed position, look or stats.'
$script:State.NoActivate = $true
$script:State.Character = 'bailong'
$script:State.SmartLooks = $script:State.NotifyRecovery = $script:State.AutoHideFullscreen = $true
$script:State.BodyPercent = 70
$script:State.BadgePercent = 120
Save-PetPosition
Assert-InteractionTest ((Get-SavedState).Character -eq 'bailong' -and (Get-SavedState).Look -eq 'fixture') 'Changing character lost the saved fish.'
$restored = Get-SavedState
Assert-InteractionTest ($restored.SmartLooks -and $restored.NotifyRecovery -and $restored.AutoHideFullscreen -and
    $restored.BodyPercent -eq 70 -and $restored.BadgePercent -eq 120) 'Pet preferences lost after save.'
Assert-InteractionTest ((Get-SavedState).NoActivate) 'An enabled preference did not survive saving.'

$script:State = @{
  AccountDetail = '5h 剩余 80%，11-20 00:30 重置'
  QueriedAt = [DateTimeOffset]::Parse('2026-11-19T15:03:24Z')
  LastError = '网络不可用'
  AccountDetailOpen = $true
  IsRefreshing = $true
}
$accountBubble = Get-RenderedBubble
Assert-InteractionTest ($accountBubble -match '11-20 00:30 重置') 'The details must include the reset time.'
Assert-InteractionTest ($accountBubble -match '11-19 23:03' -and $accountBubble -match '网络不可用') 'An old value must show its successful refresh time and the current failure.'

$interactionTestNativeCode = @'
using System;
using System.Runtime.InteropServices;
public static class PetWindowTestNative {
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hwnd, int message, IntPtr wparam, IntPtr lparam);
    [DllImport("user32.dll")] public static extern IntPtr GetFocus();
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(System.Drawing.Point point);
    [DllImport("user32.dll")] public static extern IntPtr GetActiveWindow();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hwnd, int index, int style);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
}
'@
Add-Type -TypeDefinition $interactionTestNativeCode -Language CSharp

# A textbox represents the user's current editor. The only displayed windows are
# these short-lived fixtures. All native messages target fixture handles directly;
# the test neither moves the real cursor nor sends input to another application.
$interactionTestEditor = [System.Windows.Forms.Form]::new()
$interactionTestPet = [BalancePetForm]::new()
$interactionTestMenu = [System.Windows.Forms.ContextMenuStrip]::new()
$interactionTestTextBox = [System.Windows.Forms.TextBox]::new()
$interactionTestEditor.Controls.Add($interactionTestTextBox)
$interactionTestEditor.StartPosition = 'Manual'
$interactionTestEditor.Location = [System.Drawing.Point]::new(40, 40)
$interactionTestEditor.Size = [System.Drawing.Size]::new(260, 120)
$interactionTestEditor.ShowInTaskbar = $false
$interactionTestPet.FormBorderStyle = 'None'
$interactionTestPet.StartPosition = 'Manual'
$interactionTestPet.Location = [System.Drawing.Point]::new(340, 40)
$interactionTestPet.Size = [System.Drawing.Size]::new(100, 100)
$interactionTestPet.ShowInTaskbar = $false
$interactionTestPet.TopMost = $true
$interactionTestMenuItem = $interactionTestMenu.Items.Add('Fixture setting')
$interactionTestBranch = $interactionTestMenu.Items.Add('Settings')
$interactionTestSub = $interactionTestBranch.DropDownItems.Add('Size')
[void]$interactionTestSub.DropDownItems.Add('100%')
$interactionTestMenuItem.CheckOnClick = $true
$interactionTestMenuItem.Checked = $true
$script:InteractionTestMouseDown = 0
$script:InteractionTestMouseUp = 0
$script:InteractionTestMenuClicks = 0
$interactionTestMenuItem.Add_Click({ $script:InteractionTestMenuClicks++ })
$interactionTestPet.Add_MouseDown({
  param($sender, $event)
  if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
    $script:InteractionTestMouseDown++
    $sender.Capture = $true
  }
})
$interactionTestPet.Add_MouseUp({
  param($sender, $event)
  if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
    $script:InteractionTestMouseUp++
    $sender.Capture = $false
  }
})
Connect-PetContextMenu -Form $interactionTestPet -Menu $interactionTestMenu

# Reproduce a competing topmost update after the framework opens each popup.
# Merely testing Visible or WS_EX_TOPMOST misses windows covered by the pet.
foreach ($popup in $interactionTestMenu, $interactionTestBranch.DropDown, $interactionTestSub.DropDown) {
  $popup.Add_Opened({
    [void][PetWindowTestNative]::SetWindowPos($interactionTestPet.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x213)
  })
}
function Assert-MenuAbovePet($Popup) {
  [Windows.Forms.Application]::DoEvents()
  $win = $Popup.Handle
  for ($i = 0; $i -lt 512; $i++) {
    $win = [PetWindowTestNative]::GetWindow($win, 2) # GW_HWNDNEXT, toward the back
    if ($win -eq $interactionTestPet.Handle -or $win -eq [IntPtr]::Zero) { break }
  }
  Assert-InteractionTest ($Popup.Visible -and $win -eq $interactionTestPet.Handle) 'Menu fell behind the topmost pet.'
  $point = $Popup.PointToScreen([Drawing.Point]::new(12, 10))
  Assert-InteractionTest ([PetWindowTestNative]::WindowFromPoint($point) -eq $Popup.Handle) 'Menu cannot receive mouse input.'
  Assert-InteractionTest ([PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Raising a popup changed input focus.'
}

try {
  $interactionTestEditor.Show()
  $interactionTestEditor.Activate()
  [void]$interactionTestTextBox.Focus()
  [System.Windows.Forms.Application]::DoEvents()
  $interactionTestFocus = [PetWindowTestNative]::GetFocus()
  $interactionTestActive = [PetWindowTestNative]::GetActiveWindow()
  Assert-InteractionTest ($interactionTestFocus -eq $interactionTestTextBox.Handle) 'Fixture textbox did not receive focus.'
  $interactionTestPet.Show()
  [System.Windows.Forms.Application]::DoEvents()
  Assert-InteractionTest ([PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Showing the pet stole textbox focus.'
  Assert-InteractionTest ([PetWindowTestNative]::GetActiveWindow() -eq $interactionTestActive) 'Showing the pet activated its window.'
  $interactionTestHandle = $interactionTestPet.Handle
  # The editor's client area stands in for the monitor. A second, adjacent
  # screen and the outer frame of a regular window must never count.
  if ([PetWindowTestNative]::GetForegroundWindow() -eq $interactionTestEditor.Handle) {
    $client = $interactionTestEditor.RectangleToScreen($interactionTestEditor.ClientRectangle)
    Assert-InteractionTest ([BalancePetForm]::FullscreenWindow($interactionTestHandle,$client) -eq $interactionTestEditor.Handle) 'Client coverage missed.'
    Assert-InteractionTest ([BalancePetForm]::FullscreenWindow($interactionTestHandle,$interactionTestEditor.Bounds) -eq [IntPtr]::Zero) 'Outer frame treated as fullscreen.'
    $client.Offset($client.Width, 0)
    Assert-InteractionTest ([BalancePetForm]::FullscreenWindow($interactionTestHandle,$client) -eq [IntPtr]::Zero) 'Other monitor treated as fullscreen.'
    'PASS: foreground client, window decorations and adjacent monitor'
  }
  function Sync-Frame { param([switch]$Force) $script:Restores++ }
  function Write-PetStatus {}
  $script:Form = $interactionTestPet
  $script:RestoreIcon = @{ Visible=$false }
  $script:State = @{ AutoHideFullscreen=$true; FullscreenHidden=$false; FullscreenBypass=[IntPtr]::Zero }
  $animTimer = @{ Interval=120 }
  $script:Restores = 0
  Set-PetFullscreen -Owner $interactionTestEditor.Handle
  Assert-InteractionTest (-not $script:Form.Visible -and $script:RestoreIcon.Visible -and $animTimer.Interval -eq 500) 'Auto-hide did not pause the display.'
  Set-PetFullscreen -Owner ([IntPtr]::Zero)
  Assert-InteractionTest ($script:Form.Visible -and -not $script:RestoreIcon.Visible -and $animTimer.Interval -eq 120) 'Auto-restore failed.'
  Set-PetFullscreen -Owner $interactionTestEditor.Handle
  $script:State.FullscreenBypass = $script:State.FullscreenOwner
  Set-PetFullscreen -Owner $interactionTestEditor.Handle
  Set-PetFullscreen -Owner $interactionTestEditor.Handle
  Assert-InteractionTest ($script:Form.Visible -and $script:Restores -eq 2) 'Manual restore did not survive the next poll.'
  Set-PetFullscreen -Owner ([IntPtr]::Zero)
  Set-PetFullscreen -Owner $interactionTestEditor.Handle
  Assert-InteractionTest (-not $script:Form.Visible) 'Manual restore suppressed subsequent fullscreen sessions.'
  $script:State.AutoHideFullscreen = $false
  Set-PetFullscreen -Owner $interactionTestEditor.Handle
  [Windows.Forms.Application]::DoEvents()
  Assert-InteractionTest ($script:Form.Visible -and $script:Form.Handle -eq $interactionTestHandle -and
      [PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Restoring changed the window handle or took input focus.'
  $interactionTestStyle = [PetWindowTestNative]::GetWindowLong($interactionTestHandle, -20)
  Assert-InteractionTest (($interactionTestStyle -band 0x08000000) -ne 0) 'The native no-activation style was not set.'
  Assert-InteractionTest (($interactionTestStyle -band 0x00000008) -ne 0) 'The native topmost style was not set.'
  $interactionTestPet.TopMost = $false
  Assert-InteractionTest (([PetWindowTestNative]::GetWindowLong($interactionTestHandle, -20) -band 0x00000008) -eq 0) 'Disabling topmost did not update its native style.'
  $interactionTestPet.TopMost = $true
  Assert-InteractionTest (([PetWindowTestNative]::GetWindowLong($interactionTestHandle, -20) -band 0x00000008) -ne 0) 'Re-enabling topmost did not restore its native style.'
  Assert-InteractionTest ([PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Changing topmost stole textbox focus.'
  $interactionTestMouseActivation = [PetWindowTestNative]::SendMessage($interactionTestHandle, 0x21, $interactionTestEditor.Handle, [IntPtr]0x02010001)
  Assert-InteractionTest ($interactionTestMouseActivation.ToInt32() -eq 3) 'Mouse activation should return MA_NOACTIVATE without eating input.'
  [void][PetWindowTestNative]::SendMessage($interactionTestHandle, 0x201, [IntPtr]1, [IntPtr]0x000A000A)
  Assert-InteractionTest ($interactionTestPet.Capture -and $script:InteractionTestMouseDown -eq 1) 'Left mouse down or drag capture was lost.'
  [void][PetWindowTestNative]::SetWindowPos($interactionTestHandle, [IntPtr]::Zero, 350, 50, 0, 0, 0x15)
  [void][PetWindowTestNative]::SendMessage($interactionTestHandle, 0x202, [IntPtr]::Zero, [IntPtr]0x000A000A)
  Assert-InteractionTest (-not $interactionTestPet.Capture -and $script:InteractionTestMouseUp -eq 1) 'Left mouse up or drag release was lost.'
  Assert-InteractionTest ([PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Clicking or moving the pet stole textbox focus.'

  # Exercise the production right-click binding and a real WinForms menu item.
  [void][PetWindowTestNative]::SendMessage($interactionTestHandle, 0x204, [IntPtr]2, [IntPtr]0x000A000A)
  [void][PetWindowTestNative]::SendMessage($interactionTestHandle, 0x205, [IntPtr]::Zero, [IntPtr]0x000A000A)
  [System.Windows.Forms.Application]::DoEvents()
  Assert-InteractionTest ($interactionTestMenu.Visible) 'Right click did not open the menu.'
  Assert-MenuAbovePet $interactionTestMenu
  Assert-InteractionTest (-not $interactionTestMenu.Bounds.IntersectsWith($interactionTestPet.Bounds)) 'Menu unnecessarily overlaps the pet.'
  Assert-InteractionTest ($null -eq $interactionTestMenu.SourceControl) 'The menu is attached to a source control that may activate the pet.'
  Assert-InteractionTest ([PetWindowTestNative]::GetActiveWindow() -eq $interactionTestActive) 'Opening the menu activated the pet.'
  Assert-InteractionTest ([PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Opening the menu stole textbox focus.'
  $interactionTestItemPoint = [System.Drawing.Point]::new($interactionTestMenuItem.Bounds.X + 8, $interactionTestMenuItem.Bounds.Y + 8)
  $interactionTestItemPosition = [IntPtr](($interactionTestItemPoint.Y -shl 16) -bor $interactionTestItemPoint.X)
  [void][PetWindowTestNative]::SendMessage($interactionTestMenu.Handle, 0x201, [IntPtr]1, $interactionTestItemPosition)
  [void][PetWindowTestNative]::SendMessage($interactionTestMenu.Handle, 0x202, [IntPtr]::Zero, $interactionTestItemPosition)
  [System.Windows.Forms.Application]::DoEvents()
  Assert-InteractionTest ($script:InteractionTestMenuClicks -eq 1 -and -not $interactionTestMenuItem.Checked) 'The menu item did not execute or toggle.'
  Assert-InteractionTest (-not $interactionTestMenu.Visible) 'The menu did not close after selection.'
  Assert-InteractionTest ([PetWindowTestNative]::GetFocus() -eq $interactionTestFocus) 'Selecting a menu item stole textbox focus.'

  # Reopen after the click and exercise both levels of submenus.
  [void][PetWindowTestNative]::SendMessage($interactionTestHandle, 0x204, [IntPtr]2, [IntPtr]0x000A000A)
  [void][PetWindowTestNative]::SendMessage($interactionTestHandle, 0x205, [IntPtr]::Zero, [IntPtr]0x000A000A)
  Assert-MenuAbovePet $interactionTestMenu
  $interactionTestBranch.ShowDropDown()
  Assert-MenuAbovePet $interactionTestBranch.DropDown
  $interactionTestSub.ShowDropDown()
  Assert-MenuAbovePet $interactionTestSub.DropDown
  Assert-MenuAbovePet $interactionTestBranch.DropDown
  Assert-MenuAbovePet $interactionTestMenu
  $interactionTestMenu.Close()
  $interactionTestMenu.Show([Drawing.Point]::new(375, 65))
  $interactionTestMenu.Close()
  [Windows.Forms.Application]::DoEvents()
  Assert-InteractionTest (-not $interactionTestMenu.Visible) 'A pending callback reopened a dismissed menu.'

  # Toggling must preserve the handle and unrelated transparency/tool styles.
  [void][PetWindowTestNative]::SetWindowLong($interactionTestHandle, -20, ($interactionTestStyle -bor 0x00080080))
  $interactionTestPet.NoActivate = $false
  Assert-InteractionTest ($interactionTestPet.Handle -eq $interactionTestHandle) 'Toggling recreated the window handle.'
  $interactionTestEnabledStyle = [PetWindowTestNative]::GetWindowLong($interactionTestHandle, -20)
  Assert-InteractionTest (($interactionTestEnabledStyle -band 0x08000000) -eq 0) 'Disabling the setting left the native no-activation style enabled.'
  Assert-InteractionTest (($interactionTestEnabledStyle -band 0x00080080) -eq 0x00080080) 'Disabling the setting discarded layered or tool-window styles.'
  $interactionTestMouseActivation = [PetWindowTestNative]::SendMessage($interactionTestHandle, 0x21, $interactionTestEditor.Handle, [IntPtr]0x02010001)
  Assert-InteractionTest ($interactionTestMouseActivation.ToInt32() -eq 1) 'Disabling the setting did not restore normal mouse activation.'
  $interactionTestPet.Activate()
  [System.Windows.Forms.Application]::DoEvents()
  Assert-InteractionTest ([PetWindowTestNative]::GetActiveWindow() -eq $interactionTestHandle) 'The pet could not activate after disabling the setting.'
  $interactionTestPet.NoActivate = $true
  Assert-InteractionTest ($interactionTestPet.Handle -eq $interactionTestHandle) 'Re-enabling the setting recreated the handle.'
  $interactionTestRestoredStyle = [PetWindowTestNative]::GetWindowLong($interactionTestHandle, -20)
  Assert-InteractionTest (($interactionTestRestoredStyle -band 0x08080080) -eq 0x08080080) 'Re-enabling the setting lost the no-activation, layered or tool-window style.'
} finally {
  $interactionTestMenu.Dispose()
  $interactionTestPet.Dispose()
  $interactionTestEditor.Dispose()
}

Write-Host 'PASS: legacy state and saved focus preference; actual WinForms startup, clicks, drag capture, popup order, submenus, menu selection, preserved native styles and restored activation.'
