# The MCP host polls this supervisor on its own thread. A per-user/temp mutex
# serializes all hosts; no PowerShell callbacks run on thread-pool threads.
function Initialize-PetSupervisor {
  param([string]$PetScript, [string]$PowerShellPath)
  $tempDirectory = [IO.Path]::GetTempPath()
  $hash = [Security.Cryptography.SHA256]::Create()
  try { $key = ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($tempDirectory.ToLowerInvariant())))).Replace('-', '').Substring(0, 24) }
  finally { $hash.Dispose() }
  $script:PetSupervisor = @{
    Script = [IO.Path]::GetFullPath($PetScript); PowerShell = $PowerShellPath
    StateFile = (Join-Path $tempDirectory 'balance-pet-supervisor.json')
    StatusFile = (Join-Path $tempDirectory 'balance-pet-status.json')
    LogFile = (Join-Path $tempDirectory "balance-pet-host-$PID.jsonl")
    TempDirectory = $tempDirectory
    Watch = $null
    Mutex = [Threading.Mutex]::new($false, ('Local\CodexBalancePetHost-' + $key))
  }
}

function Write-PetSupervisorLog {
  param([string]$Event, [hashtable]$Details = @{})
  try {
    $record = @{ timestamp = [datetime]::UtcNow.ToString('o'); pid = $PID; event = $Event; details = $Details }
    [IO.File]::AppendAllText($script:PetSupervisor.LogFile, (($record | ConvertTo-Json -Depth 4 -Compress) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
  } catch { }
}

function ConvertTo-PetSupervisorDate {
  param($Value)
  if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
  return [DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
}

# The host, watchdog and task tracker must agree about which desktop is alive.
# Never count a background quota CLI as a new desktop session.
function Get-PetDesktopProcess {
  param([string[]]$ProcessNames = @('ChatGPT','Codex'), [string]$PathFilter = '*OpenAI.Codex*')
  $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
  $oldest = $null
  foreach ($candidate in @(Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue)) {
    try {
      if ($candidate.SessionId -ne $sessionId) { continue }
      $path = $candidate.Path
      if (-not $path) {
        # ChatGPT cannot be our command-line helper. Avoid a false shutdown
        # if an elevated desktop momentarily prevents reading its path.
        if ($candidate.ProcessName -ne 'ChatGPT' -and
            (-not $candidate.MainWindowHandle -or $candidate.MainWindowHandle -eq [IntPtr]::Zero)) { continue }
      } elseif (($PathFilter -and $path -notlike $PathFilter) -or
          $path -match '[\\/](?:bin[\\/](?:[^\\/]+[\\/])?|resources[\\/])codex\.exe$') { continue }
      if ($null -eq $oldest -or $candidate.StartTime -lt $oldest.StartTime) { $oldest = $candidate }
    } catch { continue }
  }
  return $oldest
}

function Get-PetSupervisorGuiSession {
  param([string[]]$ProcessNames = @('ChatGPT','Codex'), [string]$PathFilter = '*OpenAI.Codex*')
  $gui = Get-PetDesktopProcess -ProcessNames $ProcessNames -PathFilter $PathFilter
  if ($gui) {
    try { return ('{0}|{1}' -f $gui.Id, $gui.StartTime.ToUniversalTime().ToString('o')) }
    catch { return $null }
  }
  return $null
}

function Get-PetSupervisorState {
  $state = @{ pid = 0; process_started_at = $null; script_path = $null; launched_at = $null; recovery_used = $false; suppressed = $null; gui_session = $null }
  try {
    $saved = Get-Content -LiteralPath $script:PetSupervisor.StateFile -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    foreach ($property in $saved.PSObject.Properties) { if ($state.ContainsKey($property.Name)) { $state[$property.Name] = $property.Value } }
  } catch { if (Test-Path -LiteralPath $script:PetSupervisor.StateFile) { throw 'Unreadable supervisor state; automatic launch paused.' } }
  return $state
}

function Save-PetSupervisorState {
  param([hashtable]$State)
  # Every reader/writer holds the same mutex. Failed writes must prevent a
  # recovery launch, otherwise another host could spend the same budget again.
  $pending = $script:PetSupervisor.StateFile + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
  try {
    [IO.File]::WriteAllText($pending, ($State | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    if (Test-Path -LiteralPath $script:PetSupervisor.StateFile) { [IO.File]::Replace($pending, $script:PetSupervisor.StateFile, [NullString]::Value) }
    else { [IO.File]::Move($pending, $script:PetSupervisor.StateFile) }
  } finally { if (Test-Path -LiteralPath $pending) { [IO.File]::Delete($pending) } }
}

function Invoke-PetSupervisorLocked {
  param([scriptblock]$Action)
  $owned = $false
  try {
    try { $owned = $script:PetSupervisor.Mutex.WaitOne(5000) }
    catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { return 'supervisor busy' }
    & $Action
  } catch {
    Write-PetSupervisorLog -Event 'supervisor-error' -Details @{ exception_type = $_.Exception.GetType().FullName }
    return 'supervisor unavailable (see host log)'
  } finally { if ($owned) { $script:PetSupervisor.Mutex.ReleaseMutex() } }
}

function Test-PetRecordedProcess {
  param($Record, $Process)
  if (-not $Record.process_started_at -or $Record.pid -ne $Process.Id) { return $false }
  try {
    $recordedStart = ConvertTo-PetSupervisorDate $Record.process_started_at
    return [Math]::Abs(($Process.StartTime.ToUniversalTime() - $recordedStart).TotalMilliseconds) -le 100
  } catch { return $false }
}

function Get-PetSupervisorProcess {
  param($Record)
  if (-not $Record.pid -or -not $Record.process_started_at) { return $null }
  try {
    $process = Get-Process -Id ([int]$Record.pid) -ErrorAction Stop
    if ($process.ProcessName -notin @('pwsh', 'powershell') -or
        $process.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId) { return $null }
    if (-not (Test-PetRecordedProcess $Record $process)) { return $null }
    return $process
  } catch { return $null }
}

function Get-PetStatusProcess {
  param($Status, [string]$PetScript)
  try {
    if ($Status.script_path -and [IO.Path]::GetFullPath([string]$Status.script_path) -eq $PetScript) {
      return Get-PetSupervisorProcess $Status
    }
  } catch { }
  return $null
}

function Get-PetSupervisorStatus {
  try { return (Get-Content -LiteralPath $script:PetSupervisor.StatusFile -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) }
  catch { return $null }
}

function Get-PetSupervisorLiveProcess {
  param([hashtable]$State)
  $process = Get-PetStatusProcess -Status $State -PetScript $script:PetSupervisor.Script
  if ($process) { return $process }
  return Get-PetStatusProcess -Status (Get-PetSupervisorStatus) -PetScript $script:PetSupervisor.Script
}

function Set-PetSupervisorProcess {
  param([hashtable]$State, $Process, [switch]$ResetBudget)
  $State.pid = $Process.Id
  $State.process_started_at = $Process.StartTime.ToUniversalTime().ToString('o')
  $State.script_path = $script:PetSupervisor.Script
  $State.launched_at = [datetime]::UtcNow.ToString('o')
  $State.suppressed = $null
  if (-not $State.gui_session) { $State.gui_session = Get-PetSupervisorGuiSession }
  if ($ResetBudget) { $State.recovery_used = $false }
}

function Get-PetSupervisorExitCause {
  param([hashtable]$State)
  $file = Join-Path $script:PetSupervisor.TempDirectory ("balance-pet-runtime-{0}.jsonl" -f $State.pid)
  $normal = $null
  try {
    $startedAt = ConvertTo-PetSupervisorDate $State.process_started_at
    foreach ($line in @(Get-Content -LiteralPath $file -Encoding UTF8 -Tail 40 -ErrorAction Stop)) {
      try { $record = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
      if ($record.pid -ne $State.pid -or (ConvertTo-PetSupervisorDate $record.timestamp) -lt $startedAt.AddSeconds(-1)) { continue }
      if ($record.event -eq 'window-closed') {
        $normal = if ($record.details.cause) { [string]$record.details.cause } else { 'window-close' }
      } elseif ($record.event -eq 'run-returned' -and -not $normal) { $normal = 'run-returned' }
    }
  } catch { }
  return $normal
}

function Start-PetSupervisorProcess {
  param([hashtable]$State)
  if (-not (Test-Path -LiteralPath $script:PetSupervisor.Script -PathType Leaf)) { throw 'Missing pet script.' }
  $command = '"' + $script:PetSupervisor.PowerShell + '" -NoProfile -NonInteractive -File "' + $script:PetSupervisor.Script + '"'
  $petProcessId = Start-HiddenProcess -CommandLine $command -WorkingDirectory (Split-Path $script:PetSupervisor.Script -Parent)
  if ($petProcessId -le 0) { throw 'Hidden pet launch failed.' }
  $process = Get-Process -Id $petProcessId -ErrorAction Stop
  Set-PetSupervisorProcess -State $State -Process $process
  Save-PetSupervisorState $State
  Write-PetSupervisorLog -Event 'pet-started' -Details @{ pet_pid = $process.Id; recovery_used = [bool]$State.recovery_used }
  return ('started (pid ' + $process.Id + ', no console window)')
}

function Update-PetSupervisorCore {
  param([hashtable]$State, [switch]$Poll)
  # Sample before reading the status, so a simultaneous manual launch cannot
  # be mistaken for one that we already checked.
  if ($Poll -and (-not $State.pid -or $State.suppressed)) {
    $statusTime = [IO.File]::GetLastWriteTimeUtc($script:PetSupervisor.StatusFile)
  }
  $live = Get-PetSupervisorLiveProcess $State
  if ($live) {
    if (-not (Test-PetRecordedProcess $State $live)) {
      # A manual launcher may start a fresh pet while existing hosts stay alive.
      Set-PetSupervisorProcess -State $State -Process $live -ResetBudget
      Save-PetSupervisorState $State
      Write-PetSupervisorLog -Event 'pet-adopted' -Details @{ pet_pid = $live.Id }
    }
    if ($Poll) {
      # Pin the verified process, not its reusable numeric PID. If the handle
      # cannot be opened, leave the full locked check enabled on every poll.
      try {
        $started = $live.StartTime
        $null = $live.Handle
        $live.Refresh()
        if (-not $live.HasExited -and $live.StartTime -eq $started) {
          $script:PetSupervisor.Watch = @{
            Process = $live; Clock = [Diagnostics.Stopwatch]::StartNew()
            StateTime = [IO.File]::GetLastWriteTimeUtc($script:PetSupervisor.StateFile)
          }
        }
      } catch { }
      if (-not $script:PetSupervisor.Watch) { $live.Dispose() }
    }
    return
  }
  if (-not $State.pid -or $State.suppressed) {
    if ($Poll) {
      $script:PetSupervisor.Watch = @{
        Process = $null; Clock = [Diagnostics.Stopwatch]::StartNew(); StatusTime = $statusTime
        StateTime = [IO.File]::GetLastWriteTimeUtc($script:PetSupervisor.StateFile)
      }
    }
    return
  }
  # Give a terminating process a chance to flush its final lifecycle record.
  if ($State.launched_at -and ([datetime]::UtcNow - (ConvertTo-PetSupervisorDate $State.launched_at)).TotalSeconds -lt 2) { return }
  $cause = Get-PetSupervisorExitCause $State
  if ($cause) { $State.suppressed = $cause }
  elseif ($State.recovery_used) { $State.suppressed = 'recovery-exhausted' }
  elseif (-not (Get-PetSupervisorGuiSession)) { $State.suppressed = 'codex-not-running' }
  if ($State.suppressed) {
    Save-PetSupervisorState $State
    Write-PetSupervisorLog -Event 'recovery-skipped' -Details @{ pet_pid = $State.pid; cause = $State.suppressed }
    return
  }
  # Persist the spent budget before CreateProcess so concurrent/new hosts can
  # never turn an unexpected exit into an endless restart loop.
  $State.recovery_used = $true
  Save-PetSupervisorState $State
  Write-PetSupervisorLog -Event 'recovery-attempt' -Details @{ previous_pid = $State.pid }
  try { $null = Start-PetSupervisorProcess $State }
  catch {
    $State.suppressed = 'recovery-launch-failed'
    Save-PetSupervisorState $State
    Write-PetSupervisorLog -Event 'recovery-failed'
  }
}

function Update-PetSupervisor {
  # Only skip work while nothing changed. Any action (including recovery)
  # always revalidates the shared record under the mutex.
  $watch = $script:PetSupervisor.Watch
  if ($watch) {
    try {
      if ($watch.Clock.ElapsedMilliseconds -lt 30000 -and
          $watch.StateTime -eq [IO.File]::GetLastWriteTimeUtc($script:PetSupervisor.StateFile)) {
        if ($watch.Process) {
          if (-not $watch.Process.HasExited) { return }
        } elseif ($watch.StatusTime -eq [IO.File]::GetLastWriteTimeUtc($script:PetSupervisor.StatusFile)) { return }
      }
    } catch { }
    if ($watch.Process) { $watch.Process.Dispose() }
    $script:PetSupervisor.Watch = $null
  }
  $null = Invoke-PetSupervisorLocked { Update-PetSupervisorCore (Get-PetSupervisorState) -Poll }
}

function Start-SupervisedPet {
  param([switch]$Automatic)
  return Invoke-PetSupervisorLocked {
    $state = Get-PetSupervisorState
    $gui = Get-PetSupervisorGuiSession
    $live = Get-PetSupervisorLiveProcess $state
    if ($live) {
      # A quick desktop restart can leave the pet alive across GUI lifetimes.
      # Record the new lifetime before a later intentional exit is observed.
      $adopt = -not (Test-PetRecordedProcess $state $live)
      $guiChanged = $gui -and $gui -ne $state.gui_session
      if ($guiChanged) {
        if ($state.gui_session) { $state.recovery_used = $false; $state.suppressed = $null }
        $state.gui_session = $gui
      }
      if ($adopt) { Set-PetSupervisorProcess -State $state -Process $live -ResetBudget }
      if ($adopt -or $guiChanged) { Save-PetSupervisorState $state }
      return 'already running'
    }
    if ($Automatic) {
      if ($gui -and $state.gui_session -and $gui -ne $state.gui_session) {
        # Reopening the desktop app begins a fresh lifetime, including after an
        # intentional stop in the previous lifetime.
        $state.pid = 0; $state.suppressed = $null; $state.recovery_used = $false
      }
      if ($state.pid) {
        Update-PetSupervisorCore $state
        return $(if ($state.suppressed) { 'not started: ' + $state.suppressed } else { 'supervising existing pet' })
      }
      if ($state.suppressed) { return ('not started: ' + $state.suppressed) }
    }
    $state.gui_session = $gui
    $state.recovery_used = $false
    $state.suppressed = $null
    try { Start-PetSupervisorProcess $state }
    catch {
      $state.suppressed = 'launch-failed'
      Save-PetSupervisorState $state
      Write-PetSupervisorLog -Event 'pet-launch-failed'
      return 'pet launch failed (see host log)'
    }
  }
}

function Stop-SupervisedPet {
  return Invoke-PetSupervisorLocked {
    $state = Get-PetSupervisorState
    $process = Get-PetSupervisorLiveProcess $state
    # Set suppression before killing, while holding the same lock as recovery.
    $state.suppressed = 'mcp-stop'
    # Another host's delayed first poll must respect a stop issued just after
    # reopening the desktop, even if the saved state still names yesterday's GUI.
    $currentGui = Get-PetSupervisorGuiSession
    if ($currentGui) { $state.gui_session = $currentGui }
    Save-PetSupervisorState $state
    Write-PetSupervisorLog -Event 'pet-stop-requested' -Details @{ pet_pid = $(if ($process) { $process.Id } else { 0 }) }
    if (-not $process) { return 'not running' }
    Stop-Process -InputObject $process -Force -ErrorAction Stop
    return 'stopped'
  }
}
