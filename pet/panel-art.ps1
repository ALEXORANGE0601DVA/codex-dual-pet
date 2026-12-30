# Read just one premultiplied BGRA frame. Browsing must never advance or
# replace the live player's archive, buffer or animation clock.
function Read-PanelClip {
  param($Clip)
  $zip = [IO.Compression.ZipFile]::OpenRead($Clip.Path)
  try {
    $index = [int][Math]::Floor($Clip.Count * 0.42)
    $entry = $zip.GetEntry("$index.bgra")
    $length = 320 * 320 * 4
    if (-not $entry -or $entry.Length -ne $length) { throw 'Invalid panel frame' }
    $pool = [Buffers.ArrayPool[byte]]::Shared
    $pixels = $pool.Rent($length)
    try {
      $stream = $entry.Open()
      try {
        $offset = 0
        while ($offset -lt $length) {
          $n = $stream.Read($pixels,$offset,($length-$offset))
          if (-not $n) { throw 'Incomplete panel frame' }
          $offset += $n
        }
      } finally { $stream.Dispose() }
      $format = [Drawing.Imaging.PixelFormat]::Format32bppPArgb
      $bitmap = [Drawing.Bitmap]::new(320,320,$format)
      try {
        $data = $bitmap.LockBits([Drawing.Rectangle]::new(0,0,320,320),'WriteOnly',$format)
        try { [Runtime.InteropServices.Marshal]::Copy($pixels,0,$data.Scan0,$length) }
        finally { $bitmap.UnlockBits($data) }
        return $bitmap
      } catch { $bitmap.Dispose(); throw }
    } finally { $pool.Return($pixels) }
  } finally { $zip.Dispose() }
}

# Use the same sprite, atlas and vector effects as the normal desktop renderer.
function New-PanelFishPose {
  param($Action)
  if (-not $Action) { throw 'Missing fish action' }
  $pose = [Drawing.Bitmap]::new(340,484)
  try {
    $g = [Drawing.Graphics]::FromImage($pose)
    try {
      $g.SmoothingMode = 'AntiAlias'
      $g.InterpolationMode = 'HighQualityBicubic'
      Draw-FishSprite -G $g -Expression $Action.Expression -AnimationFrame 2 -Bob 0
      if ($Action.Effect) {
        $bounds = if ($Action.Expression -eq 'normal') { $script:SubjectBounds }
                  else { [PetArt]::AlphaBounds($script:Sprites[$Action.Expression],8) }
        Draw-FishAccent -G $g -Effect $Action.Effect -Frame 6 -Bounds $bounds
      }
    } finally { $g.Dispose() }
    return $pose
  } catch { $pose.Dispose(); throw }
}

# The panel owns only the returned thumbnail. Release all full-size art now.
function New-PanelArt {
  param(
    [ValidateSet('fish','dragon','clip','action','hajimi','hajimi-action')][string]$Kind,
    [string]$Id,
    [ValidateRange(16,512)][int]$Size = 144
  )
  if ($Kind -eq 'fish') { return New-FishThumbnail -File $Id -Size $Size }
  $src = switch ($Kind) {
    'dragon' { [Drawing.Bitmap]::FromFile($script:BailongLooks[$Id].Path) }
    'clip'   { Read-PanelClip $script:BailongClips[$Id] }
    'action' { New-PanelFishPose $script:FishActions[$Id] }
    'hajimi' { [Drawing.Bitmap]::FromFile((Get-HajimiArtPath -Look $Id -Pose (Get-HajimiIdle $Id))) }
    'hajimi-action' { [Drawing.Bitmap]::FromFile((Get-HajimiArtPath -Look $script:State.HajimiLook -Pose $Id)) }
  }
  $image = $null
  try {
    if ([long]$src.Width * $src.Height -gt 16777216) { throw 'Oversized panel source' }
    $bounds = [PetArt]::AlphaBounds($src,12,$true)
    $scale = ($Size - 2) / [double][Math]::Max($bounds[2],$bounds[3])
    $w = [Math]::Max(1,[int]($bounds[2]*$scale))
    $h = [Math]::Max(1,[int]($bounds[3]*$scale))
    # Preserve the narrow aspect ratio of upright poses so they can use the card's full height.
    $width = if ($Kind -in 'hajimi-action','hajimi') { $w+2 } else { $Size }
    $rect = [Drawing.Rectangle]::new((($width-$w)/2),(($Size-$h)/2),$w,$h)
    $image = [Drawing.Bitmap]::new($width,$Size,[Drawing.Imaging.PixelFormat]::Format32bppPArgb)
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
