param([string]$TestRoot = [IO.Path]::GetTempPath())
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. (Join-Path $repo 'pet\pet-recovery.ps1')
function Assert-Discovery {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw $Message }
}

# Only fixtures are visible to the discovery functions. Never invoke the desktop or a real CLI.
$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
$now = [datetime]::UtcNow
$desktop = @{ ProcessName='ChatGPT'; Id=11; Path='C:\OpenAI.Codex_1\app\ChatGPT.exe'; StartTime=$now; SessionId=$session }
$renamed = @{ ProcessName='Codex'; Id=12; Path='C:\OpenAI.Codex_1\app\Codex.exe'; StartTime=$now.AddSeconds(1); SessionId=$session }
$helper = @{ ProcessName='Codex'; Id=13; Path='C:\OpenAI.Codex_1\app\resources\codex.exe'; StartTime=$now.AddSeconds(-5); SessionId=$session }
$other = @{ ProcessName='ChatGPT'; Id=14; Path=$desktop.Path; StartTime=$now.AddSeconds(-10); SessionId=$session + 1 }
$script:probes = 0
function Get-Process {
  param([string[]]$Name, [int]$Id)
  $script:probes++
  foreach ($record in $processes) {
    if ($Id -eq $record.Id -or $record.ProcessName -in $Name) { $record }
  }
}
$processes = @($helper,$other)
Assert-Discovery (-not (Get-PetSupervisorGuiSession)) 'A CLI or a desktop from another session kept the pet alive.'
$processes += $renamed
Assert-Discovery ((Get-PetSupervisorGuiSession) -eq ('12|' + $renamed.StartTime.ToString('o'))) 'Codex desktop not recognized.'
$processes += $desktop
Assert-Discovery ((Get-PetDesktopProcess).Id -eq 11) 'The earliest desktop instance should define the session.'
Assert-Discovery ((Get-PetDesktopProcess -ProcessNames 'Codex').Id -eq 12) 'The process filter was ignored.'
Assert-Discovery (-not (Get-PetDesktopProcess -PathFilter '*OtherBuild*')) 'The path filter was ignored.'
$desktop.Path = $null
Assert-Discovery ((Get-PetDesktopProcess).Id -eq 11) 'An inaccessible ChatGPT path caused a false exit.'
$helper.Path = 'C:\OpenAI.Codex\bin\version\codex.exe'
$processes = @($helper)
Assert-Discovery (-not (Get-PetDesktopProcess -PathFilter '*')) 'A versioned CLI counted as the GUI.'
$helper.Path = $null
$helper.MainWindowHandle = [IntPtr]::Zero
Assert-Discovery (-not (Get-PetDesktopProcess)) 'A hidden Codex process was mistaken for the desktop.'
$helper.MainWindowHandle = [IntPtr]::new(42)
Assert-Discovery ((Get-PetDesktopProcess).Id -eq 13) 'An inaccessible Codex path hid its visible desktop.'
$processes = @(@{ ProcessName='pwsh'; Id=15; StartTime=$now; SessionId=$session })
$scriptPath = Join-Path $repo 'pet\balance-pet.ps1'
$record = @{ pid=15; process_started_at=$now.ToString('o'); script_path=$scriptPath }
Assert-Discovery ([bool](Get-PetStatusProcess -Status $record -PetScript $scriptPath)) 'A matching status was rejected.'
Assert-Discovery (-not (Get-PetStatusProcess -Status $record -PetScript ($scriptPath + '.old'))) 'Another script was adopted.'
$record.process_started_at = $now.AddSeconds(-5)
Assert-Discovery (-not (Get-PetStatusProcess -Status $record -PetScript $scriptPath)) 'A reused PID was adopted.'
$record.process_started_at = $null
Assert-Discovery (-not (Get-PetStatusProcess -Status $record -PetScript $scriptPath)) 'PID alone should not be trusted.'
'PASS: desktop session, CLI exclusion, script path, launch timestamp and PID checks.'
if ($PSVersionTable.PSVersion.Major -lt 7) { return }

. (Join-Path $repo 'pet\account-client.ps1')
$root = Join-Path ([IO.Path]::GetFullPath($TestRoot)) ('cli discovery ' + [guid]::NewGuid().ToString('N'))
$bin = Join-Path $root 'OpenAI\Codex\bin'
$old = Join-Path $bin 'v1\codex.exe'
$new = Join-Path $bin 'v2\codex.exe'
$empty = Join-Path $bin 'v3\codex.exe'
$gui = Join-Path $root 'OpenAI.Codex_1\app\Codex.exe'
$bundled = Join-Path $root 'OpenAI.Codex_1\app\resources\codex.exe'
$processes = @($renamed)
$renamed.Path = $gui
function New-FixtureStart {
  $start = [Diagnostics.ProcessStartInfo]::new()
  $start.Environment.Clear()
  $start.Environment['LOCALAPPDATA'] = $root
  return $start
}
try {
  foreach ($item in $old,$empty,$gui,$bundled) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($item))
    [IO.File]::WriteAllText($item, 'fixture')
  }
  [IO.File]::WriteAllText($empty, '')
  [IO.File]::SetLastWriteTimeUtc($old, $now.AddMinutes(-2))
  $start = New-FixtureStart
  Set-AccountClientCli $start
  Assert-Discovery ($start.Environment['BALANCE_CODEX_PATH'] -eq $old) 'Missing valid versioned CLI.'
  # MCP launches can omit the optional OS environment variable. Exercise the
  # real child start path and inspect only the two discovery variables in a stub.
  $oldOS = $env:OS
  $oldLocal = $env:LOCALAPPDATA
  $probeScript = Join-Path $root 'check-discovery.mjs'
  $nodePath = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
  $namedPaths = @{}
  try {
    $env:OS = $null
    $env:LOCALAPPDATA = $root
    foreach ($name in 'BALANCE_CODEX_PATH','CODEX_CLI_PATH','CODEX_EXECUTABLE_PATH','BALANCE_PET_CLI_PROBED') {
      $namedPaths[$name] = [Environment]::GetEnvironmentVariable($name)
      [Environment]::SetEnvironmentVariable($name,$null)
    }
    [IO.File]::WriteAllText($probeScript,'console.log(JSON.stringify([process.env.BALANCE_PET_CLI_PROBED,process.env.BALANCE_CODEX_PATH]))')
    $proc = Start-AccountClientProcess -Config @{Node=$nodePath;AccountScript=$probeScript} -Mode '--stream-json'
    try {
      if (-not $proc.WaitForExit(5000)) { throw 'Startup probe timed out' }
      $output = $proc.StandardOutput.ReadToEnd() | ConvertFrom-Json
      Assert-Discovery ($output[0] -eq '1' -and $output[1] -eq $old) 'A minimal launcher environment lost the CLI path'
    } finally { Close-AccountClientProcess -Process $proc }
  } finally {
    $env:OS = $oldOS
    $env:LOCALAPPDATA = $oldLocal
    foreach ($name in $namedPaths.Keys) { [Environment]::SetEnvironmentVariable($name,$namedPaths[$name]) }
    [IO.File]::Delete($probeScript)
  }
  $sameCache = $script:AccountCliCache
  $start = New-FixtureStart
  Set-AccountClientCli $start
  Assert-Discovery ([object]::ReferenceEquals($sameCache, $script:AccountCliCache)) 'Unchanged install was rescanned.'
  $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($new))
  [IO.File]::WriteAllText($new, 'fixture')
  [IO.Directory]::SetLastWriteTimeUtc($bin, $now.AddMinutes(1))
  Assert-Discovery ((Get-AccountDesktopCli $root) -eq $new) 'The old CLI hid a new version.'
  [IO.File]::WriteAllText($new, '')
  Assert-Discovery ((Get-AccountDesktopCli $root) -eq $old) 'An incomplete installation stayed cached.'
  [IO.File]::WriteAllText($new, 'fixture')
  $script:AccountCliCache.Expires = $now.AddMinutes(-1)
  Assert-Discovery ((Get-AccountDesktopCli $root) -eq $new) 'An in-place upgrade was never rediscovered.'
  $start = New-FixtureStart
  $start.Environment['BALANCE_CODEX_PATH'] = $gui
  $start.Environment['CODEX_CLI_PATH'] = $old
  $start.Environment['CODEX_EXECUTABLE_PATH'] = $bundled
  Set-AccountClientCli $start
  Assert-Discovery (-not $start.Environment['BALANCE_CODEX_PATH'] -and $start.Environment['CODEX_CLI_PATH'] -eq $old) 'The GUI superseded a valid explicit path.'
  $start.Environment['BALANCE_CODEX_PATH'] = $bundled
  Set-AccountClientCli $start
  Assert-Discovery ($start.Environment['BALANCE_CODEX_PATH'] -eq $bundled) 'An explicit path lost priority.'
  [IO.File]::Delete($old)
  [IO.File]::Delete($new)
  $start = New-FixtureStart
  Set-AccountClientCli $start
  Assert-Discovery (-not $start.Environment['BALANCE_CODEX_PATH'] -and $start.Environment['BALANCE_PET_CLI_PROBED'] -eq '1') 'Missing CLI should not launch the GUI or repeat the PowerShell probe.'
  $helper.Path = $bundled
  $processes += $helper
  Assert-Discovery ((Get-AccountDesktopCli $root) -eq $bundled) 'The running helper was missed.'
  $before = $script:probes
  Assert-Discovery ((Get-AccountDesktopCli $root) -eq $bundled -and $script:probes -eq $before) 'Repeated running-CLI probe.'
  'PASS: explicit CLI priority, GUI rejection, cache hits, updates, removal and running helper fallback.'
} finally {
  foreach ($item in $old,$new,$empty,$gui,$bundled) { if ([IO.File]::Exists($item)) { [IO.File]::Delete($item) } }
  foreach ($item in @('OpenAI\Codex\bin\v1','OpenAI\Codex\bin\v2','OpenAI\Codex\bin\v3','OpenAI\Codex\bin','OpenAI\Codex','OpenAI','OpenAI.Codex_1\app\resources','OpenAI.Codex_1\app','OpenAI.Codex_1')) {
    $directory = Join-Path $root $item
    if ([IO.Directory]::Exists($directory)) { [IO.Directory]::Delete($directory) }
  }
  if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root) }
}
