param(
  [string]$TestRoot = (Join-Path ([System.IO.Path]::GetTempPath()) 'codex-balance-pet-install-tests')
)

$ErrorActionPreference = 'Stop'
$installTestRepo = Split-Path $PSScriptRoot -Parent
$installTestScript = Join-Path $installTestRepo 'tools\install.ps1'
$installTestHome = Join-Path ([System.IO.Path]::GetFullPath($TestRoot)) ('home with spaces-' + [guid]::NewGuid().ToString('N'))
$installTestPet = Join-Path $installTestHome 'pets\balance-pet'
$installTestMarket = Join-Path $installTestHome 'local-marketplaces\balance'
$installTestState = Join-Path $installTestPet 'pet-state.json'
$installTestLog = Join-Path $installTestPet 'data\balance-log.csv'
$installTestStateText = '{"x":17,"y":23,"look":"fixture","stats":true}'
$installTestLogText = "timestamp,balance,currency,source,window`n2026-01-01 00:00:00,12.34,CNY,fixture,fixture`n"
$installTestOriginalHome = $env:CODEX_HOME
$installTestOriginalAccount = $env:BALANCE_ACCOUNT_SCRIPT

function Assert-InstallTest {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw $Message }
}

New-Item -ItemType Directory -Force -Path (Split-Path $installTestLog -Parent) | Out-Null
[System.IO.File]::WriteAllText($installTestState, $installTestStateText)
[System.IO.File]::WriteAllText($installTestLog, $installTestLogText)

# Simulate incomplete ZIP/web uploads. Add the missing dot files one by one.
# These checks must fail before any installation directories are created.
$incompleteRepo = Join-Path $installTestHome 'partial-source'
$partialInstaller = Join-Path $incompleteRepo 'tools\install.ps1'
$partialHome = Join-Path $installTestHome 'partial-destination'
[void][IO.Directory]::CreateDirectory((Split-Path $partialInstaller -Parent))
Copy-Item -LiteralPath $installTestScript -Destination $partialInstaller
foreach ($missing in 'plugin\.agents\plugins\marketplace.json', 'plugin\plugins\balance\.codex-plugin\plugin.json', 'plugin\plugins\balance\.mcp.json') {
  $missingPath = Join-Path $incompleteRepo $missing
  $exception = $null
  try { & $partialInstaller -CodexHome $partialHome -NoRestart }
  catch { $exception = $_.Exception.Message }
  Assert-InstallTest ($exception -and $exception.Contains($missingPath)) "Incomplete package did not report $missing"
  Assert-InstallTest (-not (Test-Path -LiteralPath $partialHome)) 'Incomplete package changed the destination.'
  [void][IO.Directory]::CreateDirectory((Split-Path $missingPath -Parent))
  Copy-Item -LiteralPath (Join-Path $installTestRepo $missing) -Destination $missingPath
}

# -NoRestart skips process discovery, stop and start. Only this fixture is installed.
for ($installTestPass = 1; $installTestPass -le 2; $installTestPass++) {
  . $installTestScript -CodexHome $installTestHome -NoRestart
  Assert-InstallTest ([System.IO.File]::ReadAllText($installTestState) -ceq $installTestStateText) 'Installation overwrote pet-state.json.'
  Assert-InstallTest ([System.IO.File]::ReadAllText($installTestLog) -ceq $installTestLogText) 'Installation overwrote the existing balance log.'
  $installTestManifest = Join-Path $installTestMarket '.agents\plugins\marketplace.json'
  Assert-InstallTest (Test-Path -LiteralPath $installTestManifest) 'Marketplace metadata was not installed.'
  Assert-InstallTest ((Get-FileHash -LiteralPath $installTestManifest).Hash -eq (Get-FileHash -LiteralPath (Join-Path $installTestRepo 'plugin\.agents\plugins\marketplace.json')).Hash) 'Marketplace metadata differs from the source.'
  $installTestMetadata = Get-Content -LiteralPath $installTestManifest -Raw | ConvertFrom-Json
  foreach ($installTestEntry in $installTestMetadata.plugins) {
    Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestMarket $installTestEntry.source.path)) 'Installed marketplace points to a missing plugin.'
  }
  $installTestMcp = Get-Content -LiteralPath (Join-Path $installTestMarket 'plugins\balance\.mcp.json') -Raw | ConvertFrom-Json
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestMarket 'plugins\balance\.codex-plugin\plugin.json')) 'Hidden plugin metadata was not installed.'
  Assert-InstallTest ($null -ne $installTestMcp.mcpServers.balance.command) 'Missing balance service.'
  Assert-InstallTest ($null -ne $installTestMcp.mcpServers.balance_pet) 'The pet MCP service was not registered.'
  foreach ($recoveryDestination in @($installTestPet, (Join-Path $installTestMarket 'plugins\balance'))) {
    $installedRecovery = Join-Path $recoveryDestination 'pet-recovery.ps1'
    Assert-InstallTest (Test-Path -LiteralPath $installedRecovery) 'The recovery supervisor was not installed alongside pet-host.ps1.'
    Assert-InstallTest ((Get-FileHash -LiteralPath $installedRecovery).Hash -eq (Get-FileHash -LiteralPath (Join-Path $installTestRepo 'pet\pet-recovery.ps1')).Hash) 'The installed recovery supervisor differs from the source.'
  }
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'rollout-files.ps1')) 'Shared session reader was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'TaskStore.cs')) 'Native task reader was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'task-activity-store.mjs')) 'Task activity helper was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'window-interaction.ps1')) 'Window interaction helper was not installed.'
  foreach ($fishFile in 'fish.ps1','fish-effects.ps1','pet-panel.ps1','PetPanel.cs','panel-art.ps1') {
    Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet $fishFile)) "Missing $fishFile"
  }
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'bailong.ps1')) 'Bailong skin support was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'hajimi.ps1')) 'Hajimi support was not installed.'
  if (Test-Path -LiteralPath (Join-Path $installTestRepo 'pet\assets\hajimi') -PathType Container) {
    foreach ($pack in @{Id='jimiq'; Count=33},@{Id='jimistd'; Count=32}) {
      $poses = @($hajimiFiles | Where-Object { $_ -like "$($pack.Id)\*.png" } | Sort-Object -Unique)
      Assert-InstallTest ($poses.Count -eq $pack.Count) "Incomplete Jiminai allowlist for $($pack.Id)"
    }
    foreach ($relative in $hajimiFiles) {
      $sourceArt = Join-Path $installTestRepo "pet\assets\hajimi\$relative"
      if (-not [IO.File]::Exists($sourceArt)) { continue }
      $installedArt = Join-Path $installTestPet "assets\hajimi\$relative"
      Assert-InstallTest ((Get-FileHash -LiteralPath $installedArt).Hash -eq (Get-FileHash -LiteralPath $sourceArt).Hash) "Missing or outdated Hajimi file $relative"
    }
  }
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'sprite-frames.ps1')) 'Sprite frame helper was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet '启动余额桌宠.vbs')) 'The VBS launcher was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'assets\pet-blink.png')) 'The closed-eye image was not installed.'
  Assert-InstallTest (Test-Path -LiteralPath (Join-Path $installTestPet 'assets\pet-working-atlas-v1.png')) 'Working animation atlas was not installed.'
}

# Complete the partial source with an empty Hajimi library, then add a small
# fixture. A missing optional library must not prevent installation or erase a
# previous copy. Unrelated files must stay out of both destinations.
$fixturePet = Join-Path $incompleteRepo 'pet'
$fixturePlugin = Join-Path $incompleteRepo 'plugin\plugins\balance'
$installedPet = Join-Path $partialHome 'pets\balance-pet'
$fixtureCache = Join-Path $partialHome 'plugins\cache\local\balance\test'
[void][IO.Directory]::CreateDirectory($fixtureCache)
Copy-PetPackageFiles (Join-Path $installTestRepo 'pet') $fixturePet ($petFiles + 'assets\pet-base.png')
Copy-PetPackageFiles (Join-Path $installTestRepo 'plugin\plugins\balance') $fixturePlugin $pluginFiles
[IO.File]::WriteAllText((Join-Path $fixturePlugin 'private.txt'), 'not for installation')
& $partialInstaller -CodexHome $partialHome -NoRestart -WithCache | Out-Null
Assert-InstallTest ([IO.File]::Exists((Join-Path $installedPet 'hajimi.ps1'))) 'An install without Hajimi images lost the module.'
Assert-InstallTest (-not [IO.Directory]::Exists((Join-Path $installedPet 'assets\hajimi'))) 'Unexpected optional assets.'
Assert-InstallTest ([IO.File]::Exists((Join-Path $fixtureCache '.mcp.json')) -and -not [IO.File]::Exists((Join-Path $fixtureCache 'private.txt'))) 'Plugin cache copy included unrelated data or lost metadata.'
# A legacy library with seven skins must install without the Jiminai packs.
$optionalFiles = foreach ($skin in 'anime','tang','classic','prism','eunuch','minister','emperor') {
  "assets\hajimi\$skin\sit.png"
}
$optionalFiles += 'assets\hajimi\tang\noodle_work.png', 'assets\hajimi\README.md',
  'assets\hajimi\licenses\gemini\LICENSE', 'assets\hajimi\licenses\hachi\LICENSES\CC-BY-NC-SA-4.0.txt'

# Install a sparse pair of V2 packs, with unknown files beside the artwork.
$jiminaiFiles = 'assets\hajimi\jimiq\sit.png', 'assets\hajimi\jimiq\idle-three.png', 'assets\hajimi\jimiq\swamped.png',
  'assets\hajimi\jimistd\sit.png', 'assets\hajimi\jimistd\peek-wide-right.png', 'assets\hajimi\jimistd\greet-noon.png',
  'assets\hajimi\licenses\jiminai\LICENSE', 'assets\hajimi\licenses\jiminai\LICENSE-skin', 'assets\hajimi\licenses\jiminai\THIRD-PARTY-NOTICES.md'
$privateFiles = 'assets\private.txt','assets\hajimi\anime\personal.png','assets\hajimi\licenses\private.txt','assets\hajimi\state.json',
  'assets\hajimi\jimiq\personal.png','assets\hajimi\jimiq\front.png','assets\hajimi\jimistd\skin.json',
  'assets\hajimi\jimistd\swamped.png','assets\hajimi\licenses\jiminai\private.txt'
foreach ($addV2 in $false,$true) {
  $inputs = if ($addV2) { $jiminaiFiles + $privateFiles } else { $optionalFiles }
  foreach ($relative in $inputs) {
    $inputFile = Join-Path $fixturePet $relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($inputFile))
    [IO.File]::WriteAllText($inputFile, "fixture $relative")
  }
  & $partialInstaller -CodexHome $partialHome -NoRestart | Out-Null
  foreach ($relative in $optionalFiles + $jiminaiFiles) {
    $outputFile = Join-Path $installedPet $relative
    if (-not $addV2 -and $relative -in $jiminaiFiles) {
      Assert-InstallTest (-not [IO.File]::Exists($outputFile)) "Legacy install created absent file $relative"
    } else {
      Assert-InstallTest ([IO.File]::ReadAllText($outputFile) -ceq "fixture $relative") "Missing packaged file $relative"
    }
  }
}
foreach ($relative in $privateFiles) {
  Assert-InstallTest (-not [IO.File]::Exists((Join-Path $installedPet $relative))) "Unrelated file copied $relative"
}

# Only a real -File invocation of the selected copy is eligible. Never pass
# the live status file or a real pet process to these regression checks.
$targetPet = Join-Path $installTestPet 'balance-pet.ps1'
$otherPet = Join-Path $installTestHome 'elsewhere\balance-pet.ps1'
$prefix = '"C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -NonInteractive'
$command = $prefix + ' -File "' + $targetPet + '"'
Assert-InstallTest (Test-InstalledPetCommand $command $targetPet) 'Shipped launcher with spaces was not recognized.'
foreach ($nearMiss in @(
    ($prefix + ' -File "' + $otherPet + '"'),
    ($prefix + ' -Command "Get-Content ' + $targetPet + '"'),
    ($prefix + ' -File "' + $otherPet + '" -File "' + $targetPet + '"'),
    ($command + ' -Preview'), ($command + ' -Headless'), ($command + ' -WatchdogProbe')
  )) {
  Assert-InstallTest (-not (Test-InstalledPetCommand $nearMiss $targetPet)) 'Unrelated command matched the installed pet.'
}
$fixtureStatus = Join-Path $installTestHome 'fixture-status.json'
[IO.File]::WriteAllText($fixtureStatus, (@{ pid=$PID; script_path=$otherPet; account_detail='private-fixture-marker' } | ConvertTo-Json))
$probeResult = @(Get-InstalledPetProcess -PetScript $targetPet -StatusFile $fixtureStatus *>&1)
Assert-InstallTest ($probeResult.Count -eq 0) 'Status for another directory was returned or printed.'

$installTestAccount = Join-Path $installTestMarket 'plugins\balance\account.mjs'
$installTestStart = New-PetLaunchStartInfo -CodexDirectory $installTestHome -PetDirectory $installTestPet -AccountScript $installTestAccount
Assert-InstallTest ($installTestStart.Environment['CODEX_HOME'] -ceq $installTestHome) 'Child launch did not inherit the chosen Codex home.'
Assert-InstallTest ($installTestStart.Environment['BALANCE_ACCOUNT_SCRIPT'] -ceq $installTestAccount) 'Child launch did not receive the installed account module.'
Assert-InstallTest ($installTestStart.CreateNoWindow -and -not $installTestStart.UseShellExecute) 'Child launch may create a console window.'
Assert-InstallTest ([System.IO.Path]::GetFileName($installTestStart.FileName) -ceq 'wscript.exe') 'Installation still launches through a console application.'
Assert-InstallTest ($installTestStart.ArgumentList[1] -ceq (Join-Path $installTestPet '启动余额桌宠.vbs')) 'Child launch lost the path containing spaces.'

# Execute the same hidden startup configuration against a stub, never the pet.
$installTestLauncherDirectory = Join-Path $installTestHome '启动 fixture with spaces'
New-Item -ItemType Directory -Force -Path $installTestLauncherDirectory | Out-Null
$installTestLauncherFile = Join-Path $installTestLauncherDirectory 'start-pet.ps1'
$installTestLauncherBody = @'
[System.IO.File]::WriteAllText((Join-Path $env:INSTALL_LAUNCH_FIXTURE 'child-environment.json'), (($env:CODEX_HOME, $env:BALANCE_ACCOUNT_SCRIPT) | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
'@
[System.IO.File]::WriteAllText($installTestLauncherFile, $installTestLauncherBody)
Copy-Item -LiteralPath (Join-Path $installTestPet '启动余额桌宠.vbs') -Destination $installTestLauncherDirectory
$installTestChildStart = New-PetLaunchStartInfo -CodexDirectory $installTestHome -PetDirectory $installTestLauncherDirectory -AccountScript $installTestAccount
$installTestChildStart.Environment['INSTALL_LAUNCH_FIXTURE'] = $installTestLauncherDirectory
$installTestChildStart.RedirectStandardOutput = $true
$installTestChildStart.RedirectStandardError = $true
$installTestChild = [System.Diagnostics.Process]::Start($installTestChildStart)
try {
  $installTestChildOutput = $installTestChild.StandardOutput.ReadToEndAsync()
  $installTestChildError = $installTestChild.StandardError.ReadToEndAsync()
  Assert-InstallTest ($installTestChild.WaitForExit(10000)) 'Hidden fixture launch timed out.'
  $null = $installTestChildOutput.GetAwaiter().GetResult()
  $null = $installTestChildError.GetAwaiter().GetResult()
  Assert-InstallTest ($installTestChild.ExitCode -eq 0) 'Hidden fixture launcher failed.'
} finally {
  if (-not $installTestChild.HasExited) { $installTestChild.Kill($true) }
  $installTestChild.Dispose()
}
$installTestChildEnvironment = Get-Content -LiteralPath (Join-Path $installTestLauncherDirectory 'child-environment.json') -Raw | ConvertFrom-Json
Assert-InstallTest ($installTestChildEnvironment.Count -eq 2) 'Fixture exposed unexpected environment values.'
Assert-InstallTest ($installTestChildEnvironment[0] -ceq $installTestHome) 'Chosen Codex home did not reach the actual child.'
Assert-InstallTest ($installTestChildEnvironment[1] -ceq $installTestAccount) 'Account module path did not reach the actual child.'
Assert-InstallTest ($env:CODEX_HOME -ceq $installTestOriginalHome) 'Installation changed the caller CODEX_HOME.'
Assert-InstallTest ($env:BALANCE_ACCOUNT_SCRIPT -ceq $installTestOriginalAccount) 'Installation changed the caller BALANCE_ACCOUNT_SCRIPT.'

Write-Host 'PASS: optional Hajimi assets and notices, dot-file preflight, exact launcher matching, private status, repeat installation preserves user data, deploys the VBS launcher and interaction/blink assets, and passes the chosen environment through a real hidden fixture launch.'
