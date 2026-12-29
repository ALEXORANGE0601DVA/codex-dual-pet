param([string]$TestRoot = (Join-Path ([IO.Path]::GetTempPath()) 'balance-pet-recovery-tests'))

$ErrorActionPreference = 'Stop'
$recoveryRepo = Split-Path $PSScriptRoot -Parent
. (Join-Path $recoveryRepo 'pet\pet-recovery.ps1')
$recoveryRoot = Join-Path ([IO.Path]::GetFullPath($TestRoot)) ([guid]::NewGuid().ToString('N'))
$recoveryHosts = [Collections.Generic.List[object]]::new()
$recoveryTemps = [Collections.Generic.List[string]]::new()
$recoveryPwsh = Join-Path $PSHOME 'pwsh.exe'

function Assert-Recovery {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw $Message }
}

function Wait-Recovery {
  param([scriptblock]$Condition, [string]$Message, [int]$Seconds = 15)
  $deadline = [datetime]::UtcNow.AddSeconds($Seconds)
  while ([datetime]::UtcNow -lt $deadline) {
    if (& $Condition) { return }
    Start-Sleep -Milliseconds 100
  }
  throw $Message
}

function Get-RecoveryLaunches {
  param($Fixture)
  try { return @(Get-Content -LiteralPath (Join-Path $Fixture.Temp 'launches.jsonl') -ErrorAction Stop | ForEach-Object { $_ | ConvertFrom-Json -ErrorAction Stop }) }
  catch { return @() }
}

function New-RecoveryFixture {
  param([string]$Name, [string]$Mode = 'wait')
  $directory = Join-Path $recoveryRoot $Name
  $tempDirectory = Join-Path $directory 'isolated temp'
  New-Item -ItemType Directory -Path $directory,$tempDirectory -Force | Out-Null
  $recoveryTemps.Add($tempDirectory)
  foreach ($file in @('pet-host.ps1','pet-recovery.ps1','winless-launch.ps1')) {
    Copy-Item -LiteralPath (Join-Path $recoveryRepo ('pet\' + $file)) -Destination $directory
  }
  # Replace only the external GUI process probe, never the supervisor, launcher,
  # stdin loop or shared-state logic. The real desktop app/account is untouched.
  $guiProbe = @'
function Get-PetSupervisorGuiSession {
  try {
    $session = [IO.File]::ReadAllText((Join-Path $script:PetSupervisor.TempDirectory 'gui-session.txt')).Trim()
    if ($session) { return $session }
  } catch { }
  return $null
}
'@
  [IO.File]::AppendAllText((Join-Path $directory 'pet-recovery.ps1'), ([Environment]::NewLine + $guiProbe))
  [IO.File]::WriteAllText((Join-Path $tempDirectory 'gui-session.txt'), 'gui-session-1')
  [IO.File]::WriteAllText((Join-Path $tempDirectory 'mode.txt'), $Mode)
  $petPath = Join-Path $directory "fixture pet ' & `%TEMP`%.ps1"
  $body = @'
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class RecoveryFixtureConsole { [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); }'
$tempDirectory = [IO.Path]::GetTempPath()
$started = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().ToString('o')
$status = @{ pid=$PID; script_path=$PSCommandPath; process_started_at=$started; updated_at=[datetime]::UtcNow.ToString('o') }
[IO.File]::WriteAllText((Join-Path $tempDirectory 'balance-pet-status.json'), ($status | ConvertTo-Json -Compress))
[IO.File]::AppendAllText((Join-Path $tempDirectory 'launches.jsonl'), ((@{ pid=$PID; process_started_at=$started; console=[RecoveryFixtureConsole]::GetConsoleWindow().ToInt64(); script=$PSCommandPath; codex=$env:CODEX_HOME } | ConvertTo-Json -Compress) + [Environment]::NewLine))
$log = Join-Path $tempDirectory "balance-pet-runtime-$PID.jsonl"
function Write-FixtureEvent([string]$Event, [string]$Cause) {
  [IO.File]::AppendAllText($log, ((@{ timestamp=[datetime]::UtcNow.ToString('o'); pid=$PID; event=$Event; details=@{ cause=$Cause } } | ConvertTo-Json -Depth 3 -Compress) + [Environment]::NewLine))
}
Write-FixtureEvent 'launch' ''
while ($true) {
  $mode = [IO.File]::ReadAllText((Join-Path $tempDirectory 'mode.txt')).Trim()
  if ($mode -eq 'crash') { Write-FixtureEvent 'unhandled-error' ''; exit 1 }
  if ($mode -in @('menu-exit','codex-not-running','window-close')) {
    Write-FixtureEvent 'window-closed' $mode
    Write-FixtureEvent 'run-returned' ''
    exit 0
  }
  Start-Sleep -Milliseconds 100
}
'@
  [IO.File]::WriteAllText($petPath, $body, [Text.UTF8Encoding]::new($false))
  return [pscustomobject]@{ Directory=$directory; Temp=$tempDirectory; Pet=$petPath }
}

function Start-RecoveryHost {
  param($Fixture)
  $start = [Diagnostics.ProcessStartInfo]::new()
  $start.FileName = $recoveryPwsh
  $start.UseShellExecute = $false; $start.CreateNoWindow = $true
  $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
  foreach ($argument in @('-NoProfile','-NonInteractive','-File',(Join-Path $Fixture.Directory 'pet-host.ps1'),'-PetScript',$Fixture.Pet)) { $start.ArgumentList.Add($argument) }
  $start.Environment['TEMP'] = $Fixture.Temp; $start.Environment['TMP'] = $Fixture.Temp
  $start.Environment['CODEX_HOME'] = Join-Path $Fixture.Directory 'empty codex home'
  $start.Environment['USERPROFILE'] = Join-Path $Fixture.Directory 'empty user home'
  $start.Environment['CODEX_MCP_NODE_PATH'] = Join-Path $PSHOME 'node.exe'
  $start.Environment['BALANCE_ACCOUNT_SCRIPT'] = Join-Path $Fixture.Directory 'no-account.mjs'
  $process = [Diagnostics.Process]::Start($start)
  $entry = [pscustomobject]@{ Process=$process; ErrorTask=$process.StandardError.ReadToEndAsync() }
  $recoveryHosts.Add($entry)
  return $entry
}

function Invoke-RecoveryTool {
  param($HostEntry, [string]$Action)
  $process = $HostEntry.Process
  $request = @{ jsonrpc='2.0'; id=1; method='tools/call'; params=@{ name='pet'; arguments=@{ action=$Action } } }
  $process.StandardInput.WriteLine(($request | ConvertTo-Json -Depth 5 -Compress)); $process.StandardInput.Flush()
  $response = $process.StandardOutput.ReadLineAsync()
  Assert-Recovery ($response.Wait(10000)) ('MCP request timed out: ' + $Action)
  $line = $response.GetAwaiter().GetResult()
  Assert-Recovery ([bool]$line) ('MCP host exited during request: ' + $Action)
  return $line | ConvertFrom-Json
}

function Test-RecoveryWatch {
  # Observe this test's own process. No desktop probe, launcher, stop request,
  # real status file or system-wide mutex is involved.
  $fixture = New-RecoveryFixture 'poll cache'
  $script:PetSupervisor = @{
    Script = $fixture.Pet; TempDirectory = $fixture.Temp; Watch = $null
    StateFile = Join-Path $fixture.Temp 'balance-pet-supervisor.json'
    StatusFile = Join-Path $fixture.Temp 'balance-pet-status.json'
    LogFile = Join-Path $fixture.Temp 'fixture-host.jsonl'
    Mutex = [Threading.Mutex]::new($false)
  }
  $counts = @{ Reads=0; Probes=0 }
  $readState = (Get-Command Get-PetSupervisorState).ScriptBlock
  $probeProcess = (Get-Command Get-PetSupervisorProcess).ScriptBlock
  function Get-PetSupervisorState { $counts.Reads++; & $readState }
  function Get-PetSupervisorProcess { param($Record); $counts.Probes++; & $probeProcess $Record }
  function Get-PetSupervisorGuiSession { return $fixtureGui }
  function Start-PetSupervisorProcess { throw 'The poll fixture must never launch a pet.' }
  try {
    $fixtureGui = 'desktop-1'
    $started = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    $savedState = @{ pid=$PID; process_started_at=$started; script_path=$fixture.Pet; launched_at=$started
      gui_session=$fixtureGui; recovery_used=$true; suppressed=$null }
    Save-PetSupervisorState $savedState
    foreach ($tick in 1..30) { Update-PetSupervisor }
    Assert-Recovery ($counts.Reads -eq 1 -and $counts.Probes -eq 1) 'Stable polls repeatedly read JSON or looked up the PID.'
    $oldHandle = $script:PetSupervisor.Watch.Process.SafeHandle
    [IO.File]::SetLastWriteTimeUtc($script:PetSupervisor.StateFile, [datetime]::UtcNow.AddHours(-1))
    Update-PetSupervisor
    Assert-Recovery ($oldHandle.IsClosed -and $counts.Reads -eq 2 -and $counts.Probes -eq 2) 'A shared state change did not release and recheck the process.'
    $script:PetSupervisor.Watch.Clock = @{ ElapsedMilliseconds=30001 }
    Update-PetSupervisor
    Assert-Recovery ($counts.Reads -eq 3 -and $counts.Probes -eq 3) 'Periodic reconciliation did not occur.'

    $null = Start-SupervisedPet -Automatic
    Assert-Recovery ((Get-PetSupervisorState).recovery_used) 'Another host replenished the same desktop recovery budget.'
    $fixtureGui = 'desktop-2'
    $result = Start-SupervisedPet -Automatic
    $after = Get-PetSupervisorState
    Assert-Recovery ($result -eq 'already running' -and $after.gui_session -eq $fixtureGui -and -not $after.recovery_used) 'A quick GUI restart did not adopt the live pet into the new desktop lifetime.'
    $after.pid = 2147483647
    $after.suppressed = 'menu-exit'
    Save-PetSupervisorState $after
    $result = Start-SupervisedPet -Automatic
    Assert-Recovery ($result -eq 'not started: menu-exit') 'A later connection undid a menu exit after quick desktop restart.'

    $script:PetSupervisor.Watch.Clock = @{ ElapsedMilliseconds=30001 }
    Update-PetSupervisor
    $before = $counts.Reads
    foreach ($tick in 1..10) { Update-PetSupervisor }
    Assert-Recovery ($counts.Reads -eq $before) 'A stopped pet still required repeated JSON reads.'
    [IO.File]::WriteAllText($script:PetSupervisor.StatusFile, ($savedState | ConvertTo-Json -Compress))
    Update-PetSupervisor
    Assert-Recovery ((Get-PetSupervisorState).pid -eq $PID) 'A new manual process was missed after a cached stop.'

    # A new manual process can inherit the old process ID. It must also
    # replace the saved timestamp and previous process's recovery budget.
    $reused = Get-PetSupervisorState
    $reused.process_started_at = [datetime]::UtcNow.AddMinutes(-5).ToString('o')
    $reused.recovery_used = $true
    Save-PetSupervisorState $reused
    $result = Start-SupervisedPet -Automatic
    $adopted = Get-PetSupervisorState
    Assert-Recovery ($result -eq 'already running' -and -not $adopted.recovery_used -and
      (Test-PetRecordedProcess $adopted (Get-Process -Id $PID))) 'An adopted process retained stale PID metadata.'
  } finally {
    if ($script:PetSupervisor.Watch.Process) { $script:PetSupervisor.Watch.Process.Dispose() }
    $script:PetSupervisor.Mutex.Dispose()
    $script:PetSupervisor = $null
  }
}

function Invoke-ShortPluginProbe {
  param($Fixture)
  $probe = Start-RecoveryHost $Fixture
  $probe.Process.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"tools/list","id":1}')
  $probe.Process.StandardInput.Flush()
  $reply = $probe.Process.StandardOutput.ReadLineAsync()
  Assert-Recovery ($reply.Wait(4000)) 'Plugin discovery waited for the automatic pet launch.'
  $toolsReply = $reply.GetAwaiter().GetResult() | ConvertFrom-Json
  Assert-Recovery ($toolsReply.result.tools.name -contains 'pet') 'Plugin discovery returned no pet tool.'
  $probe.Process.StandardInput.Close()
  Assert-Recovery ($probe.Process.WaitForExit(3000)) 'A short-lived discovery host kept running after EOF.'
}

try {
  Test-RecoveryWatch
  # Startup opens short-lived discovery hosts before the persistent connection.
  # Their status/launch files must be untouched even if there is a crashed pet to recover.
  $probeFixture = New-RecoveryFixture 'short plugin discovery'
  $probeState = Join-Path $probeFixture.Temp 'balance-pet-supervisor.json'
  Invoke-ShortPluginProbe $probeFixture
  Assert-Recovery (-not (Test-Path -LiteralPath $probeState)) 'A discovery host reserved an automatic launch.'
  $past = [datetime]::UtcNow.AddMinutes(-1).ToString('o')
  $crashed = @{ pid=2147483647; launched_at=$past; process_started_at=$past; gui_session='gui-session-1'; script_path=$probeFixture.Pet; recovery_used=$false; suppressed=$null } | ConvertTo-Json -Compress
  [IO.File]::WriteAllText($probeState, $crashed)
  Invoke-ShortPluginProbe $probeFixture
  Assert-Recovery ([IO.File]::ReadAllText($probeState) -ceq $crashed) 'Discovery consumed a pending crash recovery.'
  Assert-Recovery (@(Get-RecoveryLaunches $probeFixture).Count -eq 0) 'Discovery launched a pet before the stable connection.'

  $stopFixture = New-RecoveryFixture 'explicit stop before startup'
  $oldSession = @{ pid=2147483647; launched_at=$past; process_started_at=$past; gui_session='previous-gui'; script_path=$stopFixture.Pet; recovery_used=$true; suppressed='recovery-exhausted' }
  $stopState = Join-Path $stopFixture.Temp 'balance-pet-supervisor.json'
  [IO.File]::WriteAllText($stopState, ($oldSession | ConvertTo-Json -Compress))
  $earlyStopHost = Start-RecoveryHost $stopFixture
  $null = Invoke-RecoveryTool $earlyStopHost 'stop'
  $null = Start-RecoveryHost $stopFixture
  $stopped = [IO.File]::ReadAllText($stopState) | ConvertFrom-Json
  Assert-Recovery ($stopped.suppressed -eq 'mcp-stop' -and $stopped.gui_session -eq 'gui-session-1') 'An early explicit stop did not record the current desktop lifetime.'
  $earlyStart = New-RecoveryFixture 'explicit start before startup'
  $earlyStartHost = Start-RecoveryHost $earlyStart
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $result = Invoke-RecoveryTool $earlyStartHost 'start'
  Assert-Recovery ($result.result.content[0].text -like '*started (pid*' -and $timer.Elapsed.TotalSeconds -lt 4.5) 'Explicit start was delayed or preempted by automatic startup.'
  Wait-Recovery { @(Get-RecoveryLaunches $earlyStart).Count -eq 1 } 'Explicit start did not reach the fixture.'
  $null = Invoke-RecoveryTool $earlyStartHost 'stop'

  # Two idle stdio hosts must share one launch and one automatic recovery budget.
  $fixture = New-RecoveryFixture 'parallel crash'
  $hostA = Start-RecoveryHost $fixture
  $hostB = Start-RecoveryHost $fixture
  Wait-Recovery { @(Get-RecoveryLaunches $fixture).Count -eq 1 } 'Concurrent hosts did not launch exactly one pet.'
  Assert-Recovery (@(Get-RecoveryLaunches $stopFixture).Count -eq 0) 'The delayed start overrode an early explicit stop.'
  $launch = @(Get-RecoveryLaunches $fixture)[0]
  Assert-Recovery ($launch.console -eq 0) 'The supervised child allocated a console window.'
  Assert-Recovery ($launch.script -ceq $fixture.Pet) 'The pet path lost quoting or Unicode.'
  Assert-Recovery ($launch.codex -ceq (Join-Path $fixture.Directory 'empty codex home')) 'The child accessed the real account home.'
  [IO.File]::WriteAllText((Join-Path $fixture.Temp 'mode.txt'), 'crash')
  Wait-Recovery { @(Get-RecoveryLaunches $fixture).Count -eq 2 } 'Idle stdio hosts did not recover an unexpected exit.'
  Wait-Recovery {
    try { (Get-Content -LiteralPath (Join-Path $fixture.Temp 'balance-pet-supervisor.json') -Raw | ConvertFrom-Json).suppressed -eq 'recovery-exhausted' } catch { $false }
  } 'A second fault did not exhaust the shared recovery budget.'
  $hostC = Start-RecoveryHost $fixture
  $null = Invoke-RecoveryTool $hostC 'status'
  Assert-Recovery (@(Get-RecoveryLaunches $fixture).Count -eq 2) 'A newly connected host reset the spent recovery budget.'
  [IO.File]::WriteAllText((Join-Path $fixture.Temp 'mode.txt'), 'wait')
  $null = Invoke-RecoveryTool $hostA 'start'
  Wait-Recovery { @(Get-RecoveryLaunches $fixture).Count -eq 3 } 'Explicit start did not reset the recovery budget.'
  $null = Invoke-RecoveryTool $hostB 'stop'
  $hostD = Start-RecoveryHost $fixture
  $null = Invoke-RecoveryTool $hostD 'status'
  Assert-Recovery (@(Get-RecoveryLaunches $fixture).Count -eq 3) 'MCP stop was undone by another host.'
  $null = Invoke-RecoveryTool $hostA 'restart'
  Wait-Recovery { @(Get-RecoveryLaunches $fixture).Count -eq 4 } 'Explicit restart did not start the pet.'
  $null = Invoke-RecoveryTool $hostA 'stop'

  # A pet launched manually is adopted even after MCP stop; no second child is
  # launched by the idle hosts. Give only this harmless child the isolated env.
  $manual = [Diagnostics.ProcessStartInfo]::new()
  $manual.FileName = $recoveryPwsh; $manual.UseShellExecute = $false; $manual.CreateNoWindow = $true
  $manual.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  foreach ($argument in @('-NoProfile','-NonInteractive','-File',$fixture.Pet)) { $manual.ArgumentList.Add($argument) }
  $manual.Environment['TEMP']=$fixture.Temp; $manual.Environment['TMP']=$fixture.Temp
  $manual.Environment['CODEX_HOME']=Join-Path $fixture.Directory 'empty codex home'
  $manualProcess = [Diagnostics.Process]::Start($manual)
  try {
    Wait-Recovery {
      try { (Get-Content -LiteralPath (Join-Path $fixture.Temp 'balance-pet-supervisor.json') -Raw | ConvertFrom-Json).pid -eq $manualProcess.Id } catch { $false }
    } 'An existing host did not adopt a manually launched pet.'
    Assert-Recovery (@(Get-RecoveryLaunches $fixture).Count -eq 5) 'Adopting a manual launch created a duplicate child.'
    $null = Invoke-RecoveryTool $hostA 'stop'
    Assert-Recovery ($manualProcess.WaitForExit(3000)) 'MCP stop did not stop the adopted pet.'
  } finally { if (-not $manualProcess.HasExited) { $manualProcess.Kill() }; $manualProcess.Dispose() }

  # A missing script must return an error while keeping MCP responsive.
  Move-Item -LiteralPath $fixture.Pet -Destination ($fixture.Pet + '.missing')
  $missingReply = Invoke-RecoveryTool $hostA 'start'
  Assert-Recovery ($missingReply.result.content[0].text -like '*launch failed*') 'Missing pet script was not reported.'
  $null = Invoke-RecoveryTool $hostA 'status'

  foreach ($cause in @('menu-exit','codex-not-running','window-close')) {
    $normal = New-RecoveryFixture $cause
    $normalHost = Start-RecoveryHost $normal
    Wait-Recovery { @(Get-RecoveryLaunches $normal).Count -eq 1 } ('Missing normal-exit fixture: ' + $cause)
    [IO.File]::WriteAllText((Join-Path $normal.Temp 'mode.txt'), $cause)
    Wait-Recovery {
      try { (Get-Content -LiteralPath (Join-Path $normal.Temp 'balance-pet-supervisor.json') -Raw | ConvertFrom-Json).suppressed -eq $cause } catch { $false }
    } ('Normal exit was not recognized: ' + $cause)
    $newHost = Start-RecoveryHost $normal
    $null = Invoke-RecoveryTool $newHost 'status'
    Assert-Recovery (@(Get-RecoveryLaunches $normal).Count -eq 1) ('A new host undid normal exit: ' + $cause)
  }

  # An abrupt exit while the GUI is gone is also intentional for recovery.
  $closed = New-RecoveryFixture 'gui closed'
  $closedHost = Start-RecoveryHost $closed
  Wait-Recovery { @(Get-RecoveryLaunches $closed).Count -eq 1 } 'Missing GUI-close fixture.'
  [IO.File]::WriteAllText((Join-Path $closed.Temp 'gui-session.txt'), '')
  [IO.File]::WriteAllText((Join-Path $closed.Temp 'mode.txt'), 'crash')
  Wait-Recovery {
    try { (Get-Content -LiteralPath (Join-Path $closed.Temp 'balance-pet-supervisor.json') -Raw | ConvertFrom-Json).suppressed -eq 'codex-not-running' } catch { $false }
  } 'An abrupt exit after GUI shutdown was recovered.'
  Assert-Recovery (@(Get-RecoveryLaunches $closed).Count -eq 1) 'The pet was restarted after GUI shutdown.'
  [IO.File]::WriteAllText((Join-Path $closed.Temp 'mode.txt'), 'wait')
  [IO.File]::WriteAllText((Join-Path $closed.Temp 'gui-session.txt'), 'gui-session-2')
  $reopenedHost = Start-RecoveryHost $closed
  Wait-Recovery { @(Get-RecoveryLaunches $closed).Count -eq 2 } 'A fresh desktop session could not start its pet.'
  $null = Invoke-RecoveryTool $reopenedHost 'stop'

  # Reused PIDs must not let a stale status record identify another process.
  $ownProcess = [Diagnostics.Process]::GetCurrentProcess()
  $wrong = @{ pid=$PID; process_started_at=$ownProcess.StartTime.ToUniversalTime().AddMinutes(-1).ToString('o') }
  Assert-Recovery (-not (Get-PetSupervisorProcess $wrong)) 'A reused PID was accepted despite a different start time.'

  Write-Host 'PASS: cached live/stopped polls, quick GUI restart, idle stdio recovery, concurrent hosts, one shared retry, no console, isolated accounts, start/stop/restart, manual adoption, missing script, normal exits, desktop shutdown/reopen and PID reuse.'
} finally {
  foreach ($entry in $recoveryHosts) {
    try { $entry.Process.StandardInput.Close() } catch { }
    try { if (-not $entry.Process.WaitForExit(3000)) { $entry.Process.Kill($true) } } catch { }
    $entry.Process.Dispose()
  }
  foreach ($tempDirectory in $recoveryTemps) {
    try {
      foreach ($line in @(Get-Content -LiteralPath (Join-Path $tempDirectory 'launches.jsonl') -ErrorAction Stop)) {
        $record = $line | ConvertFrom-Json
        $process = Get-Process -Id $record.pid -ErrorAction SilentlyContinue
        if ($process -and $record.process_started_at -and [Math]::Abs(($process.StartTime.ToUniversalTime() - (ConvertTo-PetSupervisorDate $record.process_started_at)).TotalMilliseconds) -le 100) {
          Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
      }
    } catch { }
  }
}
