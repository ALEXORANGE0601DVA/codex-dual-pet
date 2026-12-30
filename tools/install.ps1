<#
  install.ps1 — 把桌宠与 Codex 插件装到当前用户的 .codex 目录（可反复执行，幂等）

  做四件事：
    1. pet\                    -> <CodexHome>\pets\balance-pet\                     桌宠常驻副本
    2. plugin\                 -> <CodexHome>\local-marketplaces\balance\（含市场清单）
       并把桌宠的启动链（pet-host.ps1 / winless-launch.ps1 / scripts\launch_balance_pet.cmd）放进插件目录
    3. 在插件目录的 .mcp.json 里确保注册 balance 与 balance_pet 两个 MCP 服务
    4. 启动桌宠并打印状态

  已存在的 data\balance-log.csv 与 pet-state.json 不会被覆盖。

  用法：
    pwsh -NoProfile -File tools\install.ps1
    pwsh -NoProfile -File tools\install.ps1 -NoRestart          # 只复制文件，不动正在跑的桌宠
    pwsh -NoProfile -File tools\install.ps1 -WithCache          # 同时刷新 Codex 的插件缓存副本
    pwsh -NoProfile -File tools\install.ps1 -CodexHome D:\x\.codex
#>
param(
  [string]$CodexHome,
  [switch]$NoRestart,
  [switch]$WithCache
)

$ErrorActionPreference = 'Stop'

if (-not $CodexHome) {
  if ($env:CODEX_HOME) { $CodexHome = $env:CODEX_HOME } else { $CodexHome = Join-Path $env:USERPROFILE '.codex' }
}
$CodexHome = [System.IO.Path]::GetFullPath($CodexHome)

$repoRoot     = Split-Path $PSScriptRoot -Parent
$petSource    = Join-Path $repoRoot 'pet'
$pluginSource = Join-Path $repoRoot 'plugin\plugins\balance'
$marketplaceSource = Join-Path $repoRoot 'plugin\.agents\plugins\marketplace.json'
# Validate the source before stopping a running copy or modifying its installation.
$petFiles = @('balance-pet.ps1', 'pet-host.ps1', 'pet-recovery.ps1', 'account-client.ps1', 'rollout-files.ps1', 'usage-reader.ps1',
    'task-activity.ps1', 'task-wait-source.ps1', 'TaskWaitStatus.cs', 'TaskStore.cs', 'task-activity-store.mjs', 'window-interaction.ps1', 'sprite-frames.ps1', 'fish.ps1', 'fish-effects.ps1', 'bailong.ps1', 'hajimi.ps1',
    'pet-panel.ps1', 'PetPanel.cs', 'panel-art.ps1', 'start-pet.ps1', 'winless-launch.ps1',
    'launch_balance_pet.cmd', '启动余额桌宠.cmd', '启动余额桌宠.vbs')
$pluginFiles = @('.codex-plugin\plugin.json', '.mcp.json', 'account.mjs', 'server.mjs',
    'scripts\launch_balance_mcp.cmd', 'skills\balance\SKILL.md', 'assets\balance.svg')
$requiredFiles = @($marketplaceSource)
$requiredFiles += foreach ($file in $pluginFiles) { Join-Path $pluginSource $file }
$requiredFiles += foreach ($file in $petFiles) { Join-Path $petSource $file }
foreach ($required in $requiredFiles) {
  if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw ('仓库不完整，缺少：' + $required) }
}
$assetSource = Join-Path $petSource 'assets'
if (-not (Get-ChildItem -LiteralPath $assetSource -File -Filter '*.png' | Where-Object {
  $_.Name -eq 'pet-base.png' -or ($_.Name -like 'pet-look-*.png' -and $_.BaseName -notmatch '-(?:normal|blink)$')
})) { throw '仓库不完整，缺少大肥鱼立绘。' }
$sourceMcp = Get-Content -LiteralPath (Join-Path $pluginSource '.mcp.json') -Raw | ConvertFrom-Json
if (-not $sourceMcp.mcpServers.balance.command) { throw '插件 .mcp.json 中缺少 balance 服务。' }

$liveRoot    = Join-Path $CodexHome 'pets\balance-pet'
$marketplaceRoot = Join-Path $CodexHome 'local-marketplaces\balance'
$marketplace = Join-Path $marketplaceRoot 'plugins\balance'
$cacheRoot   = Join-Path $CodexHome 'plugins\cache\local\balance'

Write-Host ('Codex home : ' + $CodexHome)
Write-Host ('桌宠副本   : ' + $liveRoot)
Write-Host ('插件目录   : ' + $marketplace)

# Only install listed package files. Leave user preferences and unrelated
# files alone, including when refreshing an existing plugin cache.
function Copy-PetPackageFiles {
  param([string]$Source, [string]$Destination, [string[]]$Files, [switch]$Optional)
  foreach ($relativePath in $Files) {
    $filePath = Join-Path $Source $relativePath
    if ($Optional -and -not [IO.File]::Exists($filePath)) { continue }
    $outPath = Join-Path $Destination $relativePath
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outPath))
    [IO.File]::Copy($filePath, $outPath, $true)
  }
}

# A script name in an editor, test, command string or another installation
# must never be treated as the installed pet. Accept the two shipped launchers.
function Test-InstalledPetCommand {
  param([string]$CommandLine, [string]$PetScript)
  $path = [regex]::Escape($PetScript)
  return $CommandLine -match ('^\s*(?:"[^"]+"|\S+)\s+-NoProfile\s+-NonInteractive\s+-File\s+(?:"' + $path + '"|' + $path + ')\s*$')
}

function Get-InstalledPetProcess {
  param([string]$PetScript, [string]$StatusFile)
  try {
    # Reuse the launcher's path, PID, process start time and session checks.
    $status = [IO.File]::ReadAllText($StatusFile) | ConvertFrom-Json
    . (Join-Path $petSource 'pet-recovery.ps1')
    $process = Get-PetStatusProcess -Status $status -PetScript $PetScript
    if (-not $process -or $process.Id -eq $PID) { return }
    $null = $process.Handle
    $row = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $process.Id) -ErrorAction Stop
    if ((Test-InstalledPetCommand $row.CommandLine $PetScript) -and -not $process.HasExited) { return $process }
  } catch {
    # Missing, incomplete or stale status is not permission to stop anything.
  }
}

function New-PetLaunchStartInfo {
  param([string]$CodexDirectory, [string]$PetDirectory, [string]$AccountScript)
  $start = [System.Diagnostics.ProcessStartInfo]::new()
  $start.FileName = Join-Path $env:SystemRoot 'System32\wscript.exe'
  $start.ArgumentList.Add('//nologo')
  $start.ArgumentList.Add((Join-Path $PetDirectory '启动余额桌宠.vbs'))
  $start.WorkingDirectory = $PetDirectory
  $start.UseShellExecute = $false
  $start.CreateNoWindow = $true
  $start.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
  # Pass the selected installation only to this child and its descendants.
  $start.Environment['CODEX_HOME'] = $CodexDirectory
  $start.Environment['BALANCE_ACCOUNT_SCRIPT'] = $AccountScript
  return $start
}

$installedScript = Join-Path $liveRoot 'balance-pet.ps1'
$statusFile = Join-Path ([System.IO.Path]::GetTempPath()) 'balance-pet-status.json'
Write-Host '=== 1) 检查当前安装目录的桌宠 ==='
if ($NoRestart) {
  Write-Host '    -NoRestart：跳过'
} else {
  $running = Get-InstalledPetProcess -PetScript $installedScript -StatusFile $statusFile
  if ($running) {
    try {
      Write-Host '    正在关闭当前安装目录的桌宠'
      if (-not $running.CloseMainWindow() -or -not $running.WaitForExit(5000)) {
        throw '桌宠仍在运行，请右键桌宠选择「退出」后重新安装。'
      }
    } finally { $running.Dispose() }
  }
}

Write-Host '=== 2) 桌宠本体 -> 常驻目录 ==='
New-Item -ItemType Directory -Force -Path (Join-Path $liveRoot 'assets') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $liveRoot 'data') | Out-Null
Copy-PetPackageFiles $petSource $liveRoot $petFiles
$fishAssets = Get-ChildItem -LiteralPath $assetSource -File -Filter 'pet-*.png' | Where-Object {
  $_.BaseName -match '^pet-(base|normal|blink|happy|sad|sleepy|working-atlas-v1|look-.+)$'
}
Copy-PetPackageFiles $assetSource (Join-Path $liveRoot 'assets') $fishAssets.Name

# Hajimi artwork is optional. Keep paths and upstream notices together.
$hajimiSource = Join-Path $assetSource 'hajimi'
if (Test-Path -LiteralPath $hajimiSource -PathType Container) {
  $hajimiFiles = @('README.md', 'licenses\gemini\LICENSE', 'licenses\hachi\LICENSE',
    'licenses\hachi\ARTWORK_LICENSE.md', 'licenses\hachi\VOICE_LICENSE.md',
    'licenses\hachi\NOTICE.md', 'licenses\hachi\LICENSES\CC-BY-NC-SA-4.0.txt', 'anime\sit_blink.png')
  $hajimiFiles += foreach ($skin in 'classic','prism','eunuch','minister','emperor') { "$skin\sit.png" }
  $hajimiFiles += foreach ($skin in 'anime','tang') {
    foreach ($pose in 'sit','sit_happy','sit_hug','sit_sleep','hang','noodle_held','noodle_panic','noodle_reach','noodle_work') {
      "$skin\$pose.png"
    }
  }
  # Jiminai packs use the active, deduplicated images only. Never copy
  # arbitrary user files or read paths from a third-party skin.json.
  $hajimiFiles += 'licenses\jiminai\LICENSE', 'licenses\jiminai\LICENSE-skin', 'licenses\jiminai\THIRD-PARTY-NOTICES.md'
  $jiminaiShared = @('sit','idle-two','stretch','yawn','pat','float','think','search','read','write',
    'delegate','run','attention','done','react','failed','sleep','greet','greet-noon','greet-evening',
    'greet-night','hum','tired','annoyed','bye','proud')
  $hajimiFiles += foreach ($pose in $jiminaiShared + @('idle-three','peek-out','peek-out-right','peek-in','peek-in-right','drawing','swamped')) {
    "jimiq\$pose.png"
  }
  $hajimiFiles += foreach ($pose in $jiminaiShared + @('peek','peek-right','peek-wide','peek-wide-right','front','standee')) {
    "jimistd\$pose.png"
  }
  Copy-PetPackageFiles $hajimiSource (Join-Path $liveRoot 'assets\hajimi') $hajimiFiles -Optional
}
if (-not (Test-Path -LiteralPath (Join-Path $liveRoot 'data\balance-log.csv'))) {
  'timestamp,balance,currency,source,window' | Set-Content -LiteralPath (Join-Path $liveRoot 'data\balance-log.csv') -Encoding utf8
}
Get-ChildItem -LiteralPath $liveRoot -File | Select-Object -ExpandProperty Name

Write-Host '=== 3) 插件 -> 插件市场目录 ==='
New-Item -ItemType Directory -Force -Path $marketplace | Out-Null
$marketplaceMetadata = Join-Path $marketplaceRoot '.agents\plugins'
New-Item -ItemType Directory -Force -Path $marketplaceMetadata | Out-Null
Copy-Item -LiteralPath $marketplaceSource -Destination (Join-Path $marketplaceMetadata 'marketplace.json') -Force
Copy-PetPackageFiles $pluginSource $marketplace $pluginFiles
# 桌宠常驻服务的启动链必须跟着插件走（Codex 只会加载插件目录里的东西）
Copy-Item -LiteralPath (Join-Path $petSource 'pet-host.ps1') -Destination $marketplace -Force
Copy-Item -LiteralPath (Join-Path $petSource 'pet-recovery.ps1') -Destination $marketplace -Force
Copy-Item -LiteralPath (Join-Path $petSource 'winless-launch.ps1') -Destination $marketplace -Force
New-Item -ItemType Directory -Force -Path (Join-Path $marketplace 'scripts') | Out-Null
Copy-Item -LiteralPath (Join-Path $petSource 'launch_balance_pet.cmd') -Destination (Join-Path $marketplace 'scripts\launch_balance_pet.cmd') -Force

Write-Host '=== 4) 注册 balance_pet MCP 服务 ==='
$mcpPath = Join-Path $marketplace '.mcp.json'
if (Test-Path -LiteralPath $mcpPath) {
  $config = Get-Content -LiteralPath $mcpPath -Raw | ConvertFrom-Json
  if ($config.mcpServers.PSObject.Properties.Name -contains 'balance_pet') {
    Write-Host '    已经注册过了，跳过'
  } else {
    $config.mcpServers | Add-Member -NotePropertyName 'balance_pet' -NotePropertyValue ([pscustomobject]@{
        command             = 'cmd.exe'
        cwd                 = '.'
        args                = @('/d', '/s', '/c', 'call', './scripts/launch_balance_pet.cmd')
        env_vars            = @('PATH', 'PATHEXT', 'SystemRoot', 'ComSpec', 'TEMP', 'TMP', 'USERPROFILE',
          'LOCALAPPDATA', 'APPDATA', 'HOME', 'CODEX_HOME', 'CODEX_MCP_NODE_PATH', 'CODEX_ELECTRON_RESOURCES_PATH')
        startup_timeout_sec = 30
        tool_timeout_sec    = 60
      })
    $json = $config | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($mcpPath, $json, [System.Text.UTF8Encoding]::new($false))
    $null = Get-Content -LiteralPath $mcpPath -Raw | ConvertFrom-Json   # 校验能解析
    Write-Host ('    已注册：' + $mcpPath)
  }
} else {
  throw ('    找不到 .mcp.json：' + $mcpPath)
}

if ($WithCache) {
  Write-Host '=== 5) 刷新 Codex 插件缓存 ==='
  $cacheDir = Get-ChildItem -LiteralPath $cacheRoot -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cacheDir) {
    $cacheFiles = $pluginFiles + @('pet-host.ps1', 'pet-recovery.ps1', 'winless-launch.ps1', 'scripts\launch_balance_pet.cmd')
    Copy-PetPackageFiles $marketplace $cacheDir.FullName $cacheFiles
    Write-Host ('    已更新：' + $cacheDir.FullName)
  } else {
    Write-Host ('    没找到已安装的缓存：先在 Codex 里装一次插件，再用 -WithCache：' + $cacheRoot)
  }
}

Write-Host '=== 6) 启动桌宠 ==='
if ($NoRestart) {
  Write-Host '    -NoRestart：跳过'
} else {
  $launchInfo = New-PetLaunchStartInfo -CodexDirectory $CodexHome -PetDirectory $liveRoot -AccountScript (Join-Path $marketplace 'account.mjs')
  $launcher = [System.Diagnostics.Process]::Start($launchInfo)
  if ($launcher) { $launcher.Dispose() }
  Start-Sleep -Seconds 12
  $started = Get-InstalledPetProcess -PetScript $installedScript -StatusFile $statusFile
  if ($started) {
    $started.Dispose()
    Write-Host '    当前安装目录的桌宠已启动'
  } else {
    Write-Host '    尚未确认本次启动，请检查是否有其他目录的桌宠正在运行。'
  }
}

Write-Host ''
Write-Host '安装完成。最后一步在 Codex 里启用插件：'
Write-Host ('  插件市场目录：' + (Join-Path $CodexHome 'local-marketplaces\balance'))
Write-Host '  打开 Codex 的插件 / 市场面板，安装 local 市场里的 balance（实时余额）；'
Write-Host '  装好之后对话框里就能问「余额多少」，Codex 启动时也会顺手把桌宠拉起来。'
Write-Host '  想直接看桌宠可以先双击 pet\启动余额桌宠.vbs（隐藏启动）。'
