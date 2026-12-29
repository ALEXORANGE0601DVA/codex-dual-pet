# Offline fixture. Never launch ffmpeg or use the default cache.
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$root = Join-Path ([IO.Path]::GetTempPath()) ('bailong-import-' + [guid]::NewGuid().ToString('N'))
$source = Join-Path $root 'source with spaces'
$cachePath = Join-Path $root 'cache'
$assetsPath = Join-Path $source 'outputs\白龙桌宠素材'
$videos = Join-Path $assetsPath '透明WebM'
$looks = Join-Path $cachePath 'looks'
$manifestPath = Join-Path $assetsPath '素材清单.json'
$oldIndex = Join-Path $cachePath 'index.json'
$oldClip = Join-Path $cachePath 'idle.zip'
$oldLook = Join-Path $looks 'happy.png'
$ids = 'idle','idle2','idle03','idle04','idle05','idle06','drag','landing','quota',
  '01','04','05','08','09','13','14','17','18','20','21','22','24','25','26',
  'work01','work02','work03','work04','work05'
$items = foreach ($id in $ids) { @{id=$id; name=$id; durationMs=167} }
$fixture = @{
  version=1; idle=$items[0]; additionalIdleAnimations=$items[1..5]
  dragAnimation=$items[6]; landingAnimation=$items[7]; quotaAnimation=$items[8]
  variants=$items[9..23]; workAnimations=$items[24..28]+@($null)
}

# Replace just the decoder process with a pair of raw BGRA frames. Exercise
# the real manifest validation, frame handling, ZIP creation and publication.
$code = [IO.File]::ReadAllText((Join-Path $repo 'tools\import-bailong.ps1'))
$start = '[Diagnostics.Process]::Start($start)'
if (-not $code.Contains($start)) { throw 'Expected decoder launch site.' }
$run = [scriptblock]::Create($code.Replace($start, '(New-ImportFixtureDecoder $id)'))
$frames = [byte[]]::new(320*320*4*2)
foreach ($i in 0..159) {
  $frames[205443+$i*4] = 255
  $frames[409600+205443+$i*4] = 220
}
function New-ImportFixtureDecoder([string]$Id) {
  $script:decodeCount++
  $length = $script:frames.Length
  if ($Id -eq $script:badId) { $length-- }
  $stream = [IO.MemoryStream]::new($script:frames, 0, $length, $false)
  $fake = [pscustomobject]@{StandardOutput=@{BaseStream=$stream}; HasExited=$true; ExitCode=0}
  $fake | Add-Member ScriptMethod WaitForExit { return $true }
  $fake | Add-Member ScriptMethod Dispose { $this.StandardOutput.BaseStream.Dispose() }
  return $fake
}
function Write-ImportManifest {
  [IO.File]::WriteAllText($manifestPath, ($fixture | ConvertTo-Json -Depth 5))
}
function Assert-OriginalCache {
  if ([IO.File]::ReadAllText($oldClip) -ne 'original clip' -or
      [IO.File]::ReadAllText($oldIndex) -ne 'original index' -or
      [IO.File]::ReadAllText($oldLook) -ne 'original artwork' -or
      (Get-ChildItem -LiteralPath $cachePath -Force -File).Count -ne 2 -or
      (Get-ChildItem -LiteralPath $cachePath -Force -Filter '.import*')) { throw 'Import changed the old cache.' }
}
function Assert-ImportFails([int]$ExpectedCalls, [string]$Reason) {
  $script:decodeCount = 0
  $failure = $null
  try { & $run -Source $source -CacheDirectory $cachePath | Out-Null } catch { $failure = $_ }
  if (-not $failure -or $script:decodeCount -ne $ExpectedCalls -or $failure.Exception.Message -notmatch $Reason) {
    throw "Unexpected failure or decode count ($script:decodeCount) for $Reason. $failure"
  }
  Assert-OriginalCache
}

try {
  foreach ($path in $videos, $looks, (Join-Path $source 'tools')) { [void][IO.Directory]::CreateDirectory($path) }
  [IO.File]::WriteAllText((Join-Path $source 'tools\ffmpeg.exe'), 'unused fixture')
  [IO.File]::WriteAllText($oldClip, 'original clip')
  [IO.File]::WriteAllText($oldIndex, 'original index')
  [IO.File]::WriteAllText($oldLook, 'original artwork')
  Write-ImportManifest
  foreach ($id in $ids[0..27]) { [IO.File]::WriteAllText((Join-Path $videos "$id.webm"), 'fixture') }
  Assert-ImportFails 0 'work05.webm'
  [IO.File]::WriteAllText((Join-Path $videos 'work05.webm'), 'fixture')
  foreach ($wrong in '04','02') {
    $fixture.variants[0].id=$wrong
    Write-ImportManifest
    Assert-ImportFails 0 '动作编号'
  }
  $fixture.variants[0].id='01'
  $fixture.workAnimations[4]=$null
  Write-ImportManifest
  Assert-ImportFails 0 '缺少动作'
  $fixture.workAnimations[4]=$items[28]
  $fixture.workAnimations[4].durationMs=0
  Write-ImportManifest
  Assert-ImportFails 0 '时长异常'
  $fixture.workAnimations[4].durationMs=167
  Write-ImportManifest
  $script:badId='work05'
  Assert-ImportFails 29 '解码中断'
  $script:badId=''
  # A conflicting folder blocks the final archive after existing and new files.
  $blocked = Join-Path $cachePath 'work05.zip'
  [void][IO.Directory]::CreateDirectory($blocked)
  Assert-ImportFails 29 'work05.zip|Move'
  [IO.Directory]::Delete($blocked)
  & $run -Source $source -CacheDirectory $cachePath | Out-Null
  if ([IO.File]::ReadAllText($oldLook) -ne 'original artwork' -or
      (Get-ChildItem -LiteralPath $cachePath -Force -Filter '.import*')) { throw 'Lost custom looks or left a staging folder.' }
  & (Join-Path $PSScriptRoot 'bailong-cache.test.ps1') -CacheDirectory $cachePath
  'PASS: manifest preflight, late decode failure, publish rollback, cache replacement and preserved looks.'
} finally {
  $physical = [IO.Path]::GetFullPath($root)
  $temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
  if ([IO.Path]::GetDirectoryName($physical) -eq $temp -and [IO.Path]::GetFileName($physical) -cmatch '^bailong-import-[0-9a-f]{32}$' -and
      [IO.Directory]::Exists($physical)) { [IO.Directory]::Delete($physical, $true) }
}
