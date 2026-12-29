param([string]$ProjectRoot = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
. (Join-Path $ProjectRoot 'pet\sprite-frames.ps1')

function Assert-Sprite($Condition, [string]$Message) {
  if (-not $Condition) { throw $Message }
}

# Load the actual selection functions without running the desktop pet or account query.
$petSource = Join-Path $ProjectRoot 'pet\balance-pet.ps1'
$parseTokens = $null; $parseErrors = $null
$petAst = [Management.Automation.Language.Parser]::ParseFile($petSource, [ref]$parseTokens, [ref]$parseErrors)
Assert-Sprite ($parseErrors.Count -eq 0) 'The desktop pet has syntax errors.'
foreach ($name in @('Get-PetLayout', 'Update-PetPace', 'Import-Bitmap', 'Set-Look', 'Get-RenderedExpression', 'Get-WorkingFrame', 'Update-PetTaskActivity', 'Clear-WorkingFrameCache', 'Get-LayeredPetFrame')) {
  $definition = $petAst.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }.GetNewClosure(), $true)
  Assert-Sprite ($null -ne $definition) ('Missing function: ' + $name)
  . ([scriptblock]::Create($definition.Extent.Text))
}

# A pending prompt stops the writing animation, including when there is other work.
function Update-TaskActivity { return $script:activitySample }
$script:WorkingAtlas = $true
$script:State = @{ TaskBusy=$false; Expression='normal'; CompletionUntil=[datetime]::MinValue }
$script:activitySample = @{ IsBusy=$true; ActiveCount=2; Phase='working'; WaitingForUser=$false; CompletedNow=$false }
Update-PetTaskActivity
Assert-Sprite ((Get-RenderedExpression) -eq 'working') 'An active task did not show the writing sprite.'
$script:activitySample.WaitingForUser = $true
Update-PetTaskActivity
Assert-Sprite ((Get-RenderedExpression) -eq 'waiting' -and (Get-WorkingFrame) -eq 0) 'A pending prompt did not stop the writing sprite.'
$script:activitySample.WaitingForUser = $false
Update-PetTaskActivity
Assert-Sprite ((Get-RenderedExpression) -eq 'working') 'Writing did not resume after the prompt was resolved.'
$script:activitySample.IsBusy = $false
$script:activitySample.ActiveCount = 0
Update-PetTaskActivity
Assert-Sprite ((Get-RenderedExpression) -eq 'normal') 'An interrupted task kept its attention badge.'

if (-not ('PetArt' -as [type])) {
  $artMatch = [regex]::Match([IO.File]::ReadAllText($petSource), '(?s)\$artCode = @''\r?\n(.*?)\r?\n''@')
  Assert-Sprite $artMatch.Success 'Missing artwork bounds helper.'
  Add-Type -TypeDefinition $artMatch.Groups[1].Value -ReferencedAssemblies @(
    [Drawing.Bitmap].Assembly.Location, [Drawing.Rectangle].Assembly.Location)
}

# Reuse the actual prepared native bitmaps without opening a desktop window.
$layerMatch = [regex]::Match([IO.File]::ReadAllText($petSource), '(?s)\$layerCode = @''\r?\n(.*?)\r?\n''@')
Assert-Sprite $layerMatch.Success 'Missing layered-window renderer.'
Add-Type -TypeDefinition $layerMatch.Groups[1].Value -ReferencedAssemblies @(
  [Drawing.Bitmap].Assembly.Location, [Drawing.Rectangle].Assembly.Location)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class PetSpriteTestPixels {
    [StructLayout(LayoutKind.Sequential)]
    private struct BITMAP {
        public int Type, Width, Height, WidthBytes;
        public ushort Planes, BitsPixel;
        public IntPtr Bits;
    }
    [DllImport("gdi32.dll", EntryPoint = "GetObjectW")]
    private static extern int GetObject(IntPtr handle, int length, out BITMAP bitmap);

    public static byte[] Read(IntPtr handle) {
        if (GetObject(handle, Marshal.SizeOf<BITMAP>(), out BITMAP bitmap) == 0 || bitmap.Bits == IntPtr.Zero)
            throw new InvalidOperationException("Expected a prepared DIB.");
        byte[] pixels = new byte[bitmap.WidthBytes * bitmap.Height];
        Marshal.Copy(bitmap.Bits, pixels, 0, pixels.Length);
        return pixels;
    }
}
'@

# The same 320px premultiplied character must fit every body/badge pairing.
# Simulate Push by publishing its hit grid without creating a native window.
$flags = [Reflection.BindingFlags]'Instance,NonPublic'
$currentHit = [PetLayer].GetField('currentHit',[Reflection.BindingFlags]'Static,NonPublic')
$sprite = [byte[]]::new(320*320*4)
[Array]::Fill($sprite, [byte]255)
foreach ($body in 70,85,100,120) {
  foreach ($badge in 70,85,100,120) {
    $layout = Get-PetLayout $body $badge
    $bitmap = [Drawing.Bitmap]::new($layout.Width,$layout.Height)
    try { $layer = [PetLayer]::Prepare($bitmap) } finally { $bitmap.Dispose() }
    try {
      $layer.SetCharacter($sprite,$layout.Side)
      $currentHit.SetValue($null, $layer.GetType().GetField('Hit',$flags).GetValue($layer))
      $center = [Drawing.Rectangle]::new(($layout.Width/2-20),200,40,40)
      Assert-Sprite ([PetLayer]::CanGrab($center)) "Unreachable character for $body / $badge"
      Assert-Sprite (-not [PetLayer]::CanGrab([Drawing.Rectangle]::new(0,0,$layout.Width,165))) 'Transparent area counted as clickable'
      Assert-Sprite (-not [PetLayer]::CanGrab([Drawing.Rectangle]::new(0,0,1,$layout.Height))) 'Single pixel was enough'
      $baseline = $layout.BadgeY + 484*$layout.Badge
      Assert-Sprite ([Math]::Abs($baseline-164-$layout.Side) -lt 0.01) 'Badge drifted from the baseline'
    } finally { $layer.Dispose() }
  }
}
$currentHit.SetValue($null,$null)
$animTimer = @{ Interval=75 }
$script:Dragon = @{ Mode='look' }
$script:Drag = @{ Active=$false }
Update-PetPace
Assert-Sprite ($animTimer.Interval -eq 500) 'Static idle timer did not slow down'
foreach ($flag in 'IsRefreshing','TaskBusy','TaskWaiting','Bubble') {
  $script:State[$flag] = $true
  Update-PetPace
  Assert-Sprite ($animTimer.Interval -eq 75) "Idle timer did not wake on $flag"
  $script:State[$flag] = $false
  Update-PetPace
}
$script:Dragon = $null
'PASS: 16 scale combinations, clickable pixels and static idle timer'

function New-PetFrame {
  param([string]$Expression, [string]$Bubble, [string]$BalanceText, [string]$StatusColor,
    [int]$AnimationFrame, [ref]$BadgeBounds)
  $script:compositions++
  $bitmap = [Drawing.Bitmap]::new(2, 2, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $bitmap.SetPixel(0, 0, [Drawing.Color]::FromArgb(128, 199, 123, 53))
  $bitmap.SetPixel(0, 1, [Drawing.Color]::FromArgb(255, $AnimationFrame, 0, 0))
  $BadgeBounds.Value = [Drawing.Rectangle]::new(10, 20, 30, 40)
  return $bitmap
}

$script:compositions = 0
$script:State = @{ BalanceText = 'fixture'; StatusColor = 'Ok'; WorkingFrames = [object[]]::new(4) }
$handle = [PetLayer+PreparedFrame].GetField('Handle', [Reflection.BindingFlags]'Instance,NonPublic')
try {
  $first = Get-LayeredPetFrame -Expression working -AnimationFrame 0 -Context 'original'
  $pixels = [PetSpriteTestPixels]::Read($handle.GetValue($first.Pixels))
  Assert-Sprite (($pixels[0..3] -join ',') -eq '26,61,99,128') 'Prepared alpha pixels changed from the previous integer premultiplication.'
  for ($i = 0; $i -lt 20; $i++) {
    $index = $i % 4
    $frame = Get-LayeredPetFrame -Expression working -AnimationFrame $index -Context 'original'
    Assert-Sprite ($frame.BadgeBounds -eq [Drawing.Rectangle]::new(10, 20, 30, 40)) 'Cached frames lost the clickable badge rectangle.'
    $pixels = [PetSpriteTestPixels]::Read($handle.GetValue($frame.Pixels))
    Assert-Sprite ($pixels[10] -eq $index) 'A reused frame showed a different animation index.'
  }
  Assert-Sprite ($script:compositions -eq 4) 'Repeated animation should prepare exactly four frames.'
  $updated = Get-LayeredPetFrame -Expression working -AnimationFrame 0 -Context 'updated quota'
  Assert-Sprite ($handle.GetValue($first.Pixels) -eq [IntPtr]::Zero -and $script:compositions -eq 5) 'Changing visible text did not release and rebuild the frame cache.'
  $forced = Get-LayeredPetFrame -Expression working -AnimationFrame 0 -Context 'updated quota' -Force
  Assert-Sprite ($handle.GetValue($updated.Pixels) -eq [IntPtr]::Zero -and $script:compositions -eq 6) 'Forced redraw reused the previous render context.'
  $waiting = Get-LayeredPetFrame -Expression waiting -AnimationFrame 0 -Context 'waiting'
  try {
    Assert-Sprite ($handle.GetValue($forced.Pixels) -eq [IntPtr]::Zero -and -not $script:State.WorkingFrameSignature) 'Waiting should release prepared animation frames.'
  } finally { $waiting.Pixels.Dispose() }
} finally {
  Clear-WorkingFrameCache
}
'PASS: four prepared writing frames, exact transparent pixels and cache invalidation.'

# Warm up at the actual canvas size. Repeated calls must not allocate another
# canvas-sized managed array per frame; allow ample room for wrapper objects.
$canvas = [Drawing.Bitmap]::new(340, 562, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
try {
  [PetLayer]::Prepare($canvas).Dispose()
  $before = [GC]::GetAllocatedBytesForCurrentThread()
  for ($i = 0; $i -lt 12; $i++) { [PetLayer]::Prepare($canvas).Dispose() }
  $allocated = [GC]::GetAllocatedBytesForCurrentThread() - $before
  Assert-Sprite ($allocated -lt 3 * $canvas.Width * $canvas.Height * 4) 'Repeated frame preparation allocated full-size pixel arrays.'
  "PASS: 12 warmed-up full-size preparations allocated $allocated managed bytes."
} finally {
  $canvas.Dispose()
}

$assetDirectory = Join-Path $ProjectRoot 'pet\assets'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('pet-sprite-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixture | Out-Null
$fixtureFiles = @()
$script:Sprites = @{}
try {
  foreach ($file in @('pet-base.png', 'pet-normal.png', 'pet-blink.png', 'pet-look-03.png')) {
    $destination = Join-Path $fixture $file
    Copy-Item -LiteralPath (Join-Path $assetDirectory $file) -Destination $destination
    $fixtureFiles += $destination
  }
  $script:LookFiles = @(Get-PetLookFiles -AssetDirectory $fixture)
  Assert-Sprite ($script:LookFiles.Count -eq 2) 'Animation frames became selectable appearances.'
  Assert-Sprite (Set-Look -File $script:LookFiles[0]) 'Default appearance did not load.'
  Assert-Sprite ($script:Sprites.ContainsKey('normal') -and $script:Sprites.ContainsKey('blink')) 'Default eye frames are missing.'
  $normal = $script:Sprites['normal']; $blink = $script:Sprites['blink']
  Assert-Sprite ($normal.Width -eq 320 -and $normal.Height -eq 400 -and $blink.Size -eq $normal.Size) 'Eye frames have incompatible dimensions.'
  Assert-Sprite ($normal.GetPixel(0, 0).A -eq 0 -and $blink.GetPixel(0, 0).A -eq 0) 'Eye frames lost their transparent background.'
  $normalBounds = [PetArt]::AlphaBounds($normal, 8); $blinkBounds = [PetArt]::AlphaBounds($blink, 8)
  for ($i = 0; $i -lt 4; $i++) {
    Assert-Sprite ([Math]::Abs($normalBounds[$i] - $blinkBounds[$i]) -le 3) 'Eye frames move or resize the character silhouette.'
  }
  $eyesChanged = $false
  foreach ($x in @(103, 111, 119, 177, 186, 193)) {
    foreach ($y in @(171, 178, 185)) {
      if ($normal.GetPixel($x, $y).ToArgb() -ne $blink.GetPixel($x, $y).ToArgb()) { $eyesChanged = $true }
    }
  }
  Assert-Sprite $eyesChanged 'The eye frames are identical.'
  $script:State.Expression = 'blink'
  Assert-Sprite ((Get-RenderedExpression) -eq 'blink') 'The default appearance stopped blinking.'

  Assert-Sprite (Set-Look -File $script:LookFiles[1]) 'Alternate appearance did not load.'
  Assert-Sprite (-not $script:Sprites.ContainsKey('normal') -and -not $script:Sprites.ContainsKey('blink')) 'Default frames leaked into another appearance.'
  Assert-Sprite ((Get-RenderedExpression) -eq 'normal') 'A missing blink frame changed the visual signature.'
  Assert-Sprite ($script:State.Expression -eq 'blink') 'Resolving an unavailable frame changed the blink timer state.'
  foreach ($expression in @('normal', 'blink')) {
    $destination = Join-Path $fixture ('pet-look-03-' + $expression + '.png')
    Copy-Item -LiteralPath (Join-Path $fixture ('pet-' + $expression + '.png')) -Destination $destination
    $fixtureFiles += $destination
  }
  $script:LookFiles = @(Get-PetLookFiles -AssetDirectory $fixture)
  Assert-Sprite ($script:LookFiles.Count -eq 2) 'Per-appearance frames became menu appearances.'
  Assert-Sprite (Set-Look -File $script:LookFiles[1]) 'Per-appearance frames did not reload.'
  Assert-Sprite ($script:Sprites.ContainsKey('normal') -and $script:Sprites.ContainsKey('blink')) 'Per-appearance frames were ignored.'
  Assert-Sprite ((Get-RenderedExpression) -eq 'blink') 'The custom blink frame was skipped.'
  Assert-Sprite (Set-Look -File $script:LookFiles[0]) 'Returning to the default appearance failed.'
  'PASS: real transparent eye frames, silhouette alignment, appearance-specific loading and no animation frames in the look menu.'
} finally {
  foreach ($sprite in $script:Sprites.Values) { $sprite.Dispose() }
  foreach ($file in $fixtureFiles) { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file } }
  Remove-Item -LiteralPath $fixture
}
