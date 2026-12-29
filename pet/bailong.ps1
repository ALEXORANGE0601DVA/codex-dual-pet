# Optional local skin. The original WebMs and the derived cache are not distributed.
$script:Dragon = $null

function Get-BailongLibrary {
  param([string]$Directory = (Join-Path $env:LOCALAPPDATA 'CodexBalancePet\Bailong-v1'))
  $path = Join-Path $Directory 'index.json'
  if (-not [IO.File]::Exists($path)) { return }
  try {
    $index = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($index.version -ne 1 -or $index.size -ne 320 -or $index.fps -ne 12 -or $index.clips.Count -ne 29) {
      throw 'Unsupported character cache'
    }
    $clips = [ordered]@{}
    foreach ($clip in $index.clips) {
      $id = [string]$clip.id
      if ($id -cnotmatch '^(?:idle(?:2|0[3-6])?|[0-9]{2}|work0[1-5]|drag|landing|quota)$' -or
          $clips.Contains($id) -or $clip.frames -lt 2 -or $clip.frames -gt 120 -or
          $clip.durationMs -lt 100 -or $clip.durationMs -gt 10000) { throw 'Invalid animation metadata' }
      $file = Join-Path $Directory "$id.zip"
      if (-not [IO.File]::Exists($file)) { throw 'Missing animation' }
      $clips[$id] = @{ Path=$file; Name=[string]$clip.name; Line=[string]$clip.line
        Count=[int]$clip.frames; Duration=[int]$clip.durationMs }
    }
    foreach ($id in 'idle','idle2','idle03','idle04','idle05','idle06','01','13','18','drag','landing','quota',
                     'work01','work02','work03','work04','work05') {
      if (-not $clips.Contains($id)) { throw 'Missing required animation' }
    }
    return $clips
  } catch {
    Write-PetRuntimeLog -Event 'bailong-index-error' -Details @{ exception_type=$_.Exception.GetType().Name }
    return
  }
}

# Optional PNGs are outside the WebM cache index and can be installed individually.
function Get-BailongLooks {
  param([string]$Directory = (Join-Path $env:LOCALAPPDATA 'CodexBalancePet\Bailong-v1\looks'))
  $names = [ordered]@{ happy='开心抱心'; daze='阿巴发呆'; puff='气鼓鼓'; star='星星眼' }
  $looks = [ordered]@{}
  foreach ($id in $names.Keys) {
    $file = Join-Path $Directory "$id.png"
    if ([IO.File]::Exists($file)) { $looks[$id] = @{ Name=$names[$id]; Path=$file } }
  }
  return $looks
}

# Match the idle video's footprint regardless of the source canvas and DPI.
function Read-BailongLook {
  param([string]$Path)
  $source = [Drawing.Bitmap]::FromFile($Path)
  $sprite = $null
  try {
    if ([long]$source.Width * $source.Height -gt 16777216) { throw 'Oversized character image' }
    $b = [PetArt]::AlphaBounds($source, 12, $true)
    $scale = 282.0 / [Math]::Max($b[2], $b[3])
    $w = [Math]::Max(1, [int]($b[2] * $scale))
    $h = [Math]::Max(1, [int]($b[3] * $scale))
    $rect = [Drawing.Rectangle]::new([int]((320 - $w) / 2), (296 - $h), $w, $h)
    $format = [Drawing.Imaging.PixelFormat]::Format32bppPArgb
    $sprite = [Drawing.Bitmap]::new(320, 320, $format)
    $g = [Drawing.Graphics]::FromImage($sprite)
    try {
      $g.InterpolationMode = 'HighQualityBicubic'
      $g.PixelOffsetMode = 'HighQuality'
      $g.DrawImage($source, $rect, $b[0], $b[1], $b[2], $b[3], [Drawing.GraphicsUnit]::Pixel)
    } finally { $g.Dispose() }
    $pixels = [byte[]]::new(320 * 320 * 4)
    $data = $sprite.LockBits([Drawing.Rectangle]::new(0,0,320,320), 'ReadOnly', $format)
    try { [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $pixels, 0, $pixels.Length) }
    finally { $sprite.UnlockBits($data) }
    return ,$pixels
  } finally {
    if ($sprite) { $sprite.Dispose() }
    $source.Dispose()
  }
}

# Cache only the selected cutout. A bad optional file never disables video playback.
function Set-BailongLook {
  param([string]$Id, [switch]$Preview, [long]$Now = [Environment]::TickCount64)
  $p = $script:Dragon
  if (-not $p) { return }
  if (-not $script:BailongLooks -or -not $script:BailongLooks.Contains($Id)) { $Id = 'dynamic' }
  if ($Id -eq 'dynamic') {
    $p.LookPixels = $null
  } elseif ($Id -ne $script:State.BailongLook -or -not $p.LookPixels) {
    try {
      $p.LookPixels = Read-BailongLook -Path $script:BailongLooks[$Id].Path
    } catch {
      Write-PetRuntimeLog -Event 'bailong-look-error' -Details @{ look=$Id; exception_type=$_.Exception.GetType().Name }
      $p.LookPixels = $null
      $Id = 'dynamic'
    }
  }
  $script:State.BailongLook = $Id
  if ($Preview) {
    $p.Pending = ''
    if ($p.Mode -eq 'once') { $p.Mode = '' }
    # An already running job can yield briefly; a new job still interrupts idle immediately.
    $p.PreviewUntil = if ($script:State.TaskBusy -or $script:State.TaskWaiting) { $Now + 3000 } else { 0L }
  }
}

# Event looks expire on the monotonic clock and never change the saved idle selection.
function Show-SmartLook {
  param([string]$Id, [long]$Now = [Environment]::TickCount64)
  if ($script:Dragon -and $script:State.SmartLooks -and $script:BailongLooks.Contains($Id)) {
    $script:Dragon.SmartId = $Id
    $script:Dragon.SmartUntil = $Now + 5000L
  }
}

function Get-SmartLook {
  param([long]$Now)
  $p = $script:Dragon
  $s = $script:State
  $id = if ($Now -lt $p.SmartUntil) { $p.SmartId }
        elseif ($s.LowBalance) { 'puff' }
        elseif ($s.LastInteraction -and ((Get-Date) - $s.LastInteraction).TotalSeconds -ge $IdleSleepSeconds) { 'daze' }
  if (-not $id -or $id -eq $s.BailongLook -or -not $script:BailongLooks.Contains($id)) { return }
  if (-not $p.SmartCache.ContainsKey($id)) {
    try { $p.SmartCache[$id] = Read-BailongLook -Path $script:BailongLooks[$id].Path }
    catch {
      # Don't keep opening a damaged PNG on every frame.
      $p.SmartCache[$id] = $null
      Write-PetRuntimeLog -Event 'bailong-look-error' -Details @{ look=$id; exception_type=$_.Exception.GetType().Name }
    }
  }
  if ($p.SmartCache[$id]) { return $id }
}

function New-BailongPlayer {
  return @{
    Id=''; Mode=''; Frame=-1; Started=0L; Duration=0; Pending=''; NextIdle=0L
    LookPixels=$null; ActiveLook=$null; PreviewUntil=0L
    SmartCache=@{}; SmartId=''; SmartUntil=0L; PendingAuto=$false; AutoOnce=$false
    Archive=$null; Pixels=[byte[]]::new(320 * 320 * 4); Layer=$null; Context=$null
  }
}

function Close-BailongPlayer {
  if (-not $script:Dragon) { return }
  if ($script:Dragon.Archive) { $script:Dragon.Archive.Dispose() }
  if ($script:Dragon.Layer) { $script:Dragon.Layer.Dispose() }
  $script:Dragon = $null
}

function Start-BailongAction {
  param([string]$Id, [switch]$Talk, [switch]$Automatic)
  if (-not $script:Dragon -or -not $script:BailongClips.Contains($Id)) { return }
  if ($Automatic -and ($script:Dragon.Pending -or
      ($script:Dragon.Mode -eq 'once' -and -not $script:Dragon.AutoOnce))) { return }
  $script:Dragon.Pending = $Id
  $script:Dragon.PendingAuto = $Automatic.IsPresent
  if ($Talk) {
    $script:State.LastInteraction = Get-Date
    if (-not (Test-PetBubbleProtected)) {
      $clip = $script:BailongClips[$Id]
      Show-Bubble -Text $clip.Line -Seconds ($clip.Duration / 1000.0)
    }
  }
}

# Use elapsed time, so slow UI ticks skip frames instead of slowing the action.
# Only a real drag overrides an explicit interaction. The question icon stays on top.
function Update-BailongMotion {
  param([long]$Now = [Environment]::TickCount64)
  $p = $script:Dragon
  $elapsed = [Math]::Max(0L, $Now - $p.Started)
  $id = ''
  $busy = $script:State.TaskWaiting -or $script:State.TaskBusy
  if ($busy -and $p.PendingAuto) { $p.Pending = '' }
  $smartId = if ($script:State.SmartLooks -and -not $busy -and -not $script:Drag.Active -and
      -not $p.Pending -and ($p.Mode -ne 'once' -or $elapsed -ge $p.Duration)) {
    Get-SmartLook -Now $Now
  }
  if ($script:Drag.Active -and $script:Drag.Moved) {
    $mode = 'drag'
    $p.PreviewUntil = 0L
    $p.Pending = ''
  } elseif ($p.Pending) {
    $mode = 'once'
    $p.PreviewUntil = 0L
    $id = $p.Pending
    $p.AutoOnce = $p.PendingAuto
    $p.Pending = ''
  } elseif ($p.Mode -eq 'once' -and $elapsed -lt $p.Duration -and -not ($busy -and $p.AutoOnce)) {
    $mode = 'once'
  } elseif ($smartId -or ($p.LookPixels -and ($Now -lt $p.PreviewUntil -or -not $busy))) {
    if ($smartId) {
      $id = 'look-' + $smartId
      $p.ActiveLook = $p.SmartCache[$smartId]
    } else {
      $id = 'look-' + $script:State.BailongLook
      $p.ActiveLook = $p.LookPixels
    }
    if ($p.Id -ne $id) {
      if ($p.Archive) { $p.Archive.Dispose(); $p.Archive = $null }
      $p.Mode = 'look'
      $p.Id = $id
      $p.Frame = -1
    }
    return 0
  } elseif ($Now -lt $p.PreviewUntil) {
    # Animated idle has no LookPixels. The overlay still reflects the real task.
    $mode = 'idle'
  } elseif ($script:State.TaskWaiting) {
    $mode = 'waiting'
  } elseif ($script:State.TaskBusy) {
    $mode = 'work'
  } else {
    $mode = 'idle'
  }
  if ($id -or $mode -ne $p.Mode -or $elapsed -ge $p.Duration) {
    switch ($mode) {
      'drag' { $id = 'drag' }
      'waiting' { $id = 'idle2' }
      'work' {
        if ($p.Mode -ne 'work' -and ([datetime]::UtcNow - $script:State.WorkStartedAt).TotalSeconds -lt 4) {
          $id = 'work01'
        } else {
          $id = 'work02','work03','work04','work05' | Where-Object { $_ -ne $p.Id } | Get-Random
        }
      }
      'idle' {
        if ($p.Mode -ne 'idle') {
          $id = 'idle'
          $p.NextIdle = $Now + 15000
        } elseif ($Now -ge $p.NextIdle) {
          $id = 'idle03','idle04','idle05','idle06' | Get-Random
          $p.NextIdle = $Now + 15000
        } else {
          $id = if ((Get-Random -Maximum 5) -eq 0) { 'idle2' } else { 'idle' }
        }
      }
    }
    $clip = $script:BailongClips[$id]
    if ($id -ne $p.Id) {
      if ($p.Archive) { $p.Archive.Dispose(); $p.Archive = $null }
      $p.Archive = [IO.Compression.ZipFile]::OpenRead($clip.Path)
      if ($p.Archive.Entries.Count -ne $clip.Count) { throw 'Bad Bailong frame count' }
    }
    $p.ActiveLook = $null
    $p.Mode = $mode
    $p.Id = $id
    $p.Started = $Now
    $p.Duration = $clip.Duration
    $p.Frame = -1
    $elapsed = 0L
  }
  return [int][Math]::Floor($elapsed * $p.Archive.Entries.Count / $p.Duration)
}

function Read-BailongFrame {
  param([int]$Frame)
  $p = $script:Dragon
  $entry = $p.Archive.Entries[$Frame]
  if ($entry.FullName -cne "$Frame.bgra" -or $entry.Length -ne $p.Pixels.Length) { throw 'Invalid Bailong frame' }
  $stream = $entry.Open()
  try {
    $n = 0
    while ($n -lt $p.Pixels.Length) {
      $read = $stream.Read($p.Pixels, $n, $p.Pixels.Length - $n)
      if (-not $read) { throw 'Incomplete Bailong frame' }
      $n += $read
    }
  } finally { $stream.Dispose() }
  $p.Frame = $Frame
}

function Get-BailongLayer {
  param([string]$Bubble, [switch]$Force, [long]$Now = [Environment]::TickCount64)
  $p = $script:Dragon
  $state = $script:State
  $frame = Update-BailongMotion -Now $Now
  $stats = if ($state.ShowStats) { $state.StatsText } else { '' }
  $context = "$($state.TaskWaiting)|$($state.BalanceText)|$($state.StatusColor)|$($state.IsRefreshing)|$stats|$Bubble"
  if ($Force -or $p.Context -cne $context) {
    $bounds = [Drawing.Rectangle]::Empty
    $expression = if ($state.TaskWaiting) { 'waiting' } else { 'normal' }
    $argsOverlay = @{ Expression=$expression; Bubble=$Bubble; BalanceText=$state.BalanceText
      StatusColor=$state.StatusColor; BadgeBounds=([ref]$bounds); OverlayOnly=$true }
    $bitmap = New-PetFrame @argsOverlay
    try {
      if ($p.Layer) { $p.Layer.Dispose() }
      $p.Layer = [PetLayer]::Prepare($bitmap)
    } finally { $bitmap.Dispose() }
    $state.BadgeBounds = $bounds
    $p.Context = $context
  } elseif ($frame -eq $p.Frame) { return }
  # Both sources use the same premultiplied 320 px footprint below the bubble.
  $side = if ($script:Layout) { $script:Layout.Side } else { 320 }
  if ($p.Mode -eq 'look') {
    $p.Frame = 0
    $p.Layer.SetCharacter($p.ActiveLook, $side)
  } else {
    if ($frame -ne $p.Frame) { Read-BailongFrame -Frame $frame }
    $p.Layer.SetCharacter($p.Pixels, $side)
  }
  return $p.Layer
}
