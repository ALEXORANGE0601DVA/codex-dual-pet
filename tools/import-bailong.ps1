# Local, opt-in conversion only. Do not distribute the generated artwork.
# Use PowerShell 7 with the original Windows v0.5.1 WebM release.
param(
  [Parameter(Mandatory)][string]$Source,
  [string]$CacheDirectory = (Join-Path $env:LOCALAPPDATA 'CodexBalancePet\Bailong-v1')
)
$ErrorActionPreference = 'Stop'
$sourceRoot = (Resolve-Path -LiteralPath $Source).Path
$decoder = Join-Path $sourceRoot 'tools\ffmpeg.exe'
$assets = Join-Path $sourceRoot 'outputs\白龙桌宠素材'
$manifest = Get-Content -Raw -Encoding utf8 -LiteralPath (Join-Path $assets '素材清单.json') | ConvertFrom-Json
if (-not [IO.File]::Exists($decoder) -or $manifest.version -ne 1) { throw '请提供包含原始透明 WebM、素材清单和 ffmpeg 的完整白龙目录。' }
# Validate the entire 0.5.1 selection before starting ffmpeg or touching the cache.
$expected = @('idle','idle2','idle03','idle04','idle05','idle06','drag','landing','quota',
  '01','04','05','08','09','13','14','17','18','20','21','22','24','25','26',
  'work01','work02','work03','work04','work05')
$remaining = [Collections.Generic.HashSet[string]]::new([string[]]$expected, [StringComparer]::Ordinal)
# The release reserves a null slot for a sixth work animation.
$selected = @($manifest.idle) + $manifest.additionalIdleAnimations + $manifest.variants +
    $manifest.dragAnimation + $manifest.landingAnimation + $manifest.quotaAnimation + $manifest.workAnimations
$clips = @($selected | Where-Object { $null -ne $_ })
foreach ($clip in $clips) {
  $id = [string]$clip.id
  if (-not $remaining.Remove($id)) { throw "无效或重复的动作编号 $id" }
  if ([int]$clip.durationMs -lt 100 -or [int]$clip.durationMs -gt 10000) { throw "动画时长异常 $id" }
  $video = [IO.FileInfo]::new((Join-Path $assets "透明WebM\$id.webm"))
  if (-not $video.Exists -or $video.Length -eq 0) { throw "缺少 $id.webm 或文件为空。" }
}
if ($remaining.Count) { throw "缺少动作 $($remaining -join ', ')" }

$cache = [IO.Path]::GetFullPath($CacheDirectory)
$stage = Join-Path $cache ('.import-' + [guid]::NewGuid().ToString('N'))
$index = [ordered]@{ version=1; size=320; fps=12; clips=@() }
$buffer = [byte[]]::new(320 * 320 * 4)

function Export-BailongClip($Clip) {
  $id = [string]$Clip.id
  $video = Join-Path $assets "透明WebM\$id.webm"
  $target = Join-Path $stage "$id.zip"
  $start = [Diagnostics.ProcessStartInfo]::new()
  $start.FileName = $decoder
  $start.UseShellExecute = $false
  $start.CreateNoWindow = $true
  $start.RedirectStandardOutput = $true
  # Decode the VP9 alpha layer explicitly, then resize in premultiplied space.
  # Every entry is one ready-to-composite BGRA frame, not a GDI straight-alpha image.
  foreach ($arg in '-v','error','-nostdin','-c:v','libvpx-vp9','-i',$video,'-an','-vf',
      'fps=12,format=gbrap,premultiply=inplace=1,scale=320:320:flags=bicubic,format=bgra',
      '-frames:v','120','-f','rawvideo','pipe:1') { $start.ArgumentList.Add($arg) }
  $proc = [Diagnostics.Process]::Start($start)
  $frames = 0
  try {
    $pipe = $proc.StandardOutput.BaseStream
    $archive = [IO.Compression.ZipFile]::Open($target, [IO.Compression.ZipArchiveMode]::Create)
    try {
      while ($true) {
        $n = 0
        while ($n -lt $buffer.Length) {
          $read = $pipe.Read($buffer, $n, $buffer.Length - $n)
          if (-not $read) { break }
          $n += $read
        }
        if ($n -eq 0) { break }
        if ($n -ne $buffer.Length) { throw "解码中断 $id" }
        if ($frames -eq 0 -and ($buffer[3] -gt 10 -or $buffer[205443] -lt 120)) { throw "请检查透明通道 $id" }
        $entry = $archive.CreateEntry("$frames.bgra", [IO.Compression.CompressionLevel]::Fastest)
        $out = $entry.Open()
        try { $out.Write($buffer, 0, $buffer.Length) } finally { $out.Dispose() }
        $frames++
      }
    } finally { $archive.Dispose() }
    if (-not $proc.WaitForExit(8000) -or $proc.ExitCode -ne 0 -or $frames -lt 2 -or $frames -gt 120 -or
        [Math]::Abs($frames - ([int]$Clip.durationMs * 0.012)) -gt 1.5) { throw "动画时长异常 $id ($frames 帧)" }
  } finally {
    if (-not $proc.HasExited) { $proc.Kill() }
    $proc.Dispose()
  }
  $name = ([string]$Clip.name -replace '^待机动作\d+ · ', '').Replace('招手/打招呼','招手')
  if ($id -eq 'idle') { $name = '轻轻呼吸' }
  if ($id -eq 'idle2') { $name = '环顾四周' }
  $index.clips += [ordered]@{ id=$id; name=$name; line=[string]$Clip.line; frames=$frames; durationMs=[int]$Clip.durationMs }
  Write-Output "  $id  $name  $frames"
}

# Encode everything first. Publish only the 29 managed archives and the index
# (last). Never move or remove the user's looks directory or unrelated files.
$files = @($expected | ForEach-Object { "$_.zip" }) + 'index.json'
$published = [Collections.Generic.List[string]]::new()
$complete = $false
[void][IO.Directory]::CreateDirectory($cache)
$lock = [IO.FileStream]::new((Join-Path $cache '.import.lock'), 'CreateNew', 'Write', 'None', 4096, [IO.FileOptions]::DeleteOnClose)
try {
  [void][IO.Directory]::CreateDirectory($stage)
  foreach ($clip in $clips) { Export-BailongClip $clip }
  [IO.File]::WriteAllText((Join-Path $stage 'index.json'), ($index | ConvertTo-Json -Depth 5))
  foreach ($file in $files) {
    $new = Join-Path $stage $file
    $live = Join-Path $cache $file
    if ([IO.File]::Exists($live)) {
      [IO.File]::Replace($new, $live, "$new.previous")
    } else {
      [IO.File]::Move($new, $live)
    }
    $published.Add($file)
  }
  $complete = $true
} finally {
  try {
    if (-not $complete) {
      foreach ($file in $files) {
        $new = Join-Path $stage $file
        $live = Join-Path $cache $file
        try {
          if ([IO.File]::Exists("$new.previous")) { [IO.File]::Move("$new.previous", $live, $true) }
          elseif ($published.Contains($file)) { [IO.File]::Move($live, $new) }
        } catch { Write-Warning "无法自动回退 $file，已保留恢复目录 $stage。" }
      }
    }
    foreach ($file in $files) {
      $new = Join-Path $stage $file
      [IO.File]::Delete($new)
      if ($complete) { [IO.File]::Delete("$new.previous") }
    }
    if ([IO.Directory]::GetFileSystemEntries($stage).Length -eq 0) { [IO.Directory]::Delete($stage) }
  } catch { Write-Warning "请检查未清理的临时导入目录 $stage。" }
  finally { $lock.Dispose() }
}
Write-Output "已导入 29 段本地动画。$cache"
