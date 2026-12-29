# Optional offline check for the locally imported Bailong 0.5.1 artwork.
param([string]$CacheDirectory = (Join-Path $env:LOCALAPPDATA 'CodexBalancePet\Bailong-v1'))
$ErrorActionPreference = 'Stop'
$timer = [Diagnostics.Stopwatch]::StartNew()
$root = (Resolve-Path -LiteralPath $CacheDirectory).Path
$index = Get-Content -LiteralPath (Join-Path $root 'index.json') -Raw -Encoding utf8 | ConvertFrom-Json
if ($index.version -ne 1 -or $index.size -ne 320 -or $index.fps -ne 12) { throw 'Unexpected Bailong cache format.' }
$expected = @('idle','idle2','idle03','idle04','idle05','idle06','drag','landing','quota',
  '01','04','05','08','09','13','14','17','18','20','21','22','24','25','26',
  'work01','work02','work03','work04','work05')
if ($index.clips.Count -ne $expected.Count -or (Compare-Object $expected $index.clips.id -CaseSensitive)) {
  throw 'Missing, extra or duplicate Bailong clips.'
}

# Check every frame in one pass. Ignore hidden RGB and minor codec noise when
# checking motion. Transparent margins need not include any particular corner.
if (-not ('BailongFrameCheck' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
public static class BailongFrameCheck {
    public static bool Inspect(byte[] frame, byte[] first, string label) {
        int clear = 0, solid = 0, changed = 0;
        for (int i = 3; i < frame.Length; i += 4) {
            if (frame[i] <= 12) clear++;
            if (frame[i] >= 200) solid++;
            if (changed >= 32 || (frame[i] < 64 && first[i] < 64)) continue;
            for (int c = i; c >= i - 3; c--) {
                if (Math.Abs(frame[c] - first[c]) > 12) { changed++; break; }
            }
        }
        if (clear < 128 || solid < 128) throw new Exception("Unexpected alpha in " + label);
        return changed >= 32;
    }
}
'@
}

$total = 0
$first = [byte[]]::new($index.size * $index.size * 4)
$next = [byte[]]::new($first.Length)
foreach ($clip in $index.clips) {
  $id = $clip.id
  $count = [int]$clip.frames
  if ($count -lt 2 -or $count -gt 120 -or [Math]::Abs($clip.durationMs * $index.fps / 1000.0 - $count) -gt 1.5) {
    throw "Invalid duration for $id"
  }
  $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $root "$id.zip"))
  try {
    if ($archive.Entries.Count -ne $count) { throw "Unexpected frame count in $id" }
    $animated = $false
    for ($i = 0; $i -lt $count; $i++) {
      $entry = $archive.Entries[$i]
      $label = "$id/$i.bgra"
      if ($entry.FullName -cne "$i.bgra" -or $entry.Length -ne $first.Length) { throw "Invalid entry $label" }
      $buffer = $next
      if ($i -eq 0) { $buffer = $first }
      $stream = $entry.Open()
      try {
        $n = 0
        while ($n -lt $buffer.Length) {
          $read = $stream.Read($buffer, $n, $buffer.Length - $n)
          if (-not $read) { throw "Truncated frame $label" }
          $n += $read
        }
        if ($stream.ReadByte() -ne -1) { throw "Oversized frame $label" }
      } finally { $stream.Dispose() }
      if ([BailongFrameCheck]::Inspect($buffer, $first, $label)) { $animated = $true }
      $total++
    }
    if (-not $animated) { throw "No visible motion in $id" }
  } finally { $archive.Dispose() }
}
'PASS: {0} Bailong clips, {1} transparent frames, visible motion in each clip ({2:N2}s)' -f $index.clips.Count, $total, $timer.Elapsed.TotalSeconds
