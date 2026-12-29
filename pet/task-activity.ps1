# Task activity is independent from token rates and from the balance app-server.
# Only lifecycle IDs/types and read-only SQLite statuses leave these readers.
. (Join-Path $PSScriptRoot 'task-wait-source.ps1')
. (Join-Path $PSScriptRoot 'rollout-files.ps1')

function Initialize-TaskActivity {
  param([string]$SessionsDirectory, [string]$CodexDirectory, [string]$NodePath, [scriptblock]$StoreReader, [scriptblock]$RuntimeReader)
  if (-not $CodexDirectory) {
    if ($env:CODEX_HOME) { $CodexDirectory = $env:CODEX_HOME }
    else { $CodexDirectory = Join-Path $env:USERPROFILE '.codex' }
  }
  if (-not $SessionsDirectory) { $SessionsDirectory = Join-Path $CodexDirectory 'sessions' }
  if (-not $NodePath) {
    $candidates = @($env:CODEX_MCP_NODE_PATH)
    if ($env:USERPROFILE) { $candidates += (Join-Path $env:USERPROFILE '.cache\codex-runtimes\codex-primary-runtime\dependencies\node\bin\node.exe') }
    $candidates += @(Get-Command node -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
    $NodePath = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
  }
  $previous = Get-Variable -Name TaskActivity -Scope Script -ErrorAction SilentlyContinue
  if ($previous -and $previous.Value -and $previous.Value.StoreProcess) {
    try { if (-not $previous.Value.StoreProcess.HasExited) { $previous.Value.StoreProcess.Kill() }; $previous.Value.StoreProcess.Dispose() } catch { }
  }
  $storeFiles = @('state_5.sqlite','state_5.sqlite-wal','thread_history_1.sqlite','thread_history_1.sqlite-wal') |
    ForEach-Object { Join-Path $CodexDirectory $_ }
  $script:TaskActivity = @{
    SessionsDir=$SessionsDirectory; CodexHome=$CodexDirectory; NodePath=$NodePath
    StoreHelper=(Join-Path $PSScriptRoot 'task-activity-store.mjs'); StoreReader=$StoreReader; RuntimeReader=$RuntimeReader
    Files=@{}; RolloutFiles=$null; PendingReads=[Collections.Generic.Queue[IO.FileInfo]]::new()
    ReadBytes=[byte[]]::new(262144)
    StoreRows=@{}; StoreAvailable=$false; LastStoreAt=[datetime]::MinValue
    StoreFiles=$storeFiles; StoreFingerprint=$null; PendingStoreFingerprint=$null; StoreNeedsRefresh=$false
    WaitSocket=(Join-Path $CodexDirectory 'app-server-control/app-server-control.sock')
    WaitRead=$null; WaitUnsupported=$false; WaitingThreads=@(); LastWaitSnapshotAt=[datetime]::MinValue
    StoreProcess=$null; StoreOutput=$null; StoreError=$null; StoreStartedAt=[datetime]::MinValue
    NativeRead=$null
    NativeStorePath=$(if ($IsWindows -and [Environment]::Is64BitProcess) { Join-Path $PSScriptRoot 'TaskStore.cs' })
    Runtime=$null; LastRuntimeAt=[datetime]::MinValue
    ObservedPrimaryTurns=(New-Object 'System.Collections.Generic.HashSet[string]')
    TerminalTurns=(New-Object 'System.Collections.Generic.HashSet[string]'); PendingCompletions=@{}
    Result=[pscustomobject]@{ IsBusy=$false; WaitingForUser=$false; ActiveCount=0; Phase='unverified'; TaskId=$null; CompletedNow=$false }
  }
}

function Get-TaskRuntime {
  $state = $script:TaskActivity
  if ($state.RuntimeReader) { return (& $state.RuntimeReader) }
  # Use the same desktop lifetime as the watchdog. A quota helper or a GUI
  # in another Windows session must never revive a stale in-progress turn.
  if (-not (Get-Command Get-PetDesktopProcess -CommandType Function -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'pet-recovery.ps1')
  }
  if (Get-Variable -Name CodexProcessNames -ErrorAction SilentlyContinue) {
    $gui=Get-PetDesktopProcess -ProcessNames $CodexProcessNames -PathFilter $CodexPathFilter
  } else { $gui=Get-PetDesktopProcess }
  $started=$null
  if ($gui) { try { $started=$gui.StartTime.ToUniversalTime() } catch { } }
  return [pscustomobject]@{ Running=[bool]$gui; StartedAt=$started }
}

function Set-TaskStoreSnapshot {
  param($Snapshot)
  $state=$script:TaskActivity
  $state.StoreAvailable = $Snapshot -and $Snapshot.available -eq $true
  if (-not $state.StoreAvailable) { return }
  $rows=@{}
  foreach ($row in @($Snapshot.threads)) { if ($row.thread_id) { $rows[[string]$row.thread_id]=$row } }
  $state.StoreRows=$rows
}

function Get-TaskStoreFingerprint {
  param([string[]]$Files)
  $parts = foreach ($path in $Files) {
    try { $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop }
    catch [Management.Automation.ItemNotFoundException] { 'missing'; continue }
    catch { return $null }
    if ($file -isnot [IO.FileInfo] -or $null -eq $file.Length) { return $null }
    "$($file.CreationTimeUtc.Ticks):$($file.LastWriteTimeUtc.Ticks):$($file.Length)"
  }
  return ($parts -join '|')
}

function Update-TaskStore {
  param([datetime]$Now = [datetime]::UtcNow)
  $state=$script:TaskActivity
  if ($state.StoreReader) {
    try { Set-TaskStoreSnapshot -Snapshot (& $state.StoreReader) } catch { $state.StoreAvailable=$false }
    $state.LastStoreAt=$now
    return
  }
  if ($state.NativeRead) {
    if (-not $state.NativeRead.IsCompleted -and ($now-$state.StoreStartedAt).TotalSeconds -le 3) { return }
    try {
      # Never block the UI thread waiting for a database lock.
      if (-not $state.NativeRead.IsCompleted) { throw 'Task store read timed out' }
      Set-TaskStoreSnapshot -Snapshot ($state.NativeRead.GetAwaiter().GetResult())
      if ($state.StoreAvailable) { $state.StoreFingerprint=$state.PendingStoreFingerprint }
    } catch {
      # Unsupported OS library or schema. Keep the existing Node path available.
      $state.NativeStorePath=$null
      $state.StoreAvailable=$false
    } finally { $state.NativeRead=$null }
  }
  if ($state.StoreProcess) {
    $finished=$false
    try { $finished=$state.StoreProcess.HasExited -and $state.StoreOutput.IsCompleted } catch { $finished=$true }
    if ($finished) {
      try {
        $json=$state.StoreOutput.GetAwaiter().GetResult()
        Set-TaskStoreSnapshot -Snapshot ($json | ConvertFrom-Json -ErrorAction Stop)
        if ($state.StoreAvailable) { $state.StoreFingerprint=$state.PendingStoreFingerprint }
      } catch { $state.StoreAvailable=$false }
      try { $state.StoreProcess.Dispose() } catch { }
      $state.StoreProcess=$null; $state.StoreOutput=$null; $state.StoreError=$null
    } elseif (($now-$state.StoreStartedAt).TotalSeconds -gt 3) {
      try { $state.StoreProcess.Kill(); $state.StoreProcess.Dispose() } catch { }
      $state.StoreProcess=$null; $state.StoreAvailable=$false
    }
  }
  $secondsSinceQuery=($now-$state.LastStoreAt).TotalSeconds
  if ($state.StoreProcess -or ($secondsSinceQuery -ge 0 -and $secondsSinceQuery -lt 2)) { return }
  if (-not [IO.File]::Exists($state.StoreFiles[0]) -or -not [IO.File]::Exists($state.StoreFiles[2])) {
    # An installation without both databases can still use rollout events.
    $state.StoreAvailable=$false
    $state.LastStoreAt=$now
    return
  }
  $fingerprint=Get-TaskStoreFingerprint -Files $state.StoreFiles
  # WAL commits can leave the main database untouched. The periodic check
  # also covers changes that Windows reports with indistinguishable metadata.
  if ($state.StoreAvailable -and -not $state.StoreNeedsRefresh -and $fingerprint -and
      $fingerprint -ceq $state.StoreFingerprint -and $secondsSinceQuery -ge 0 -and $secondsSinceQuery -lt 20) { return }
  $state.LastStoreAt=$now
  $state.StoreNeedsRefresh=$false
  # Commit only the fingerprint sampled before a successful read. A write
  # while either reader runs must still cause a new query on the next poll.
  $state.PendingStoreFingerprint=$fingerprint
  $state.StoreStartedAt=$now
  if ($state.NativeStorePath) {
    try {
      if (-not ('PetTaskStore' -as [type])) { Add-Type -Path $state.NativeStorePath -ErrorAction Stop }
      $state.NativeRead=[PetTaskStore]::ReadAsync($state.CodexHome)
      return
    } catch { $state.NativeStorePath=$null }
  }
  if (-not $state.NodePath -or -not (Test-Path -LiteralPath $state.StoreHelper)) { $state.StoreAvailable=$false; return }
  try {
    $start=[Diagnostics.ProcessStartInfo]::new()
    $start.FileName=$state.NodePath
    if ($start.PSObject.Properties['ArgumentList']) { $start.ArgumentList.Add($state.StoreHelper); $start.ArgumentList.Add($state.CodexHome) }
    else { $start.Arguments='"' + $state.StoreHelper.Replace('"','\"') + '" "' + $state.CodexHome.TrimEnd('\').Replace('"','\"') + '"' }
    $start.UseShellExecute=$false; $start.CreateNoWindow=$true; $start.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
    $start.RedirectStandardOutput=$true; $start.RedirectStandardError=$true
    $start.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $process=[Diagnostics.Process]::new(); $process.StartInfo=$start
    if (-not $process.Start()) { $process.Dispose(); $state.StoreAvailable=$false; return }
    $state.StoreProcess=$process
    $state.StoreOutput=$process.StandardOutput.ReadToEndAsync()
    $state.StoreError=$process.StandardError.ReadToEndAsync()
  } catch { $state.StoreAvailable=$false }
}

function New-TaskRolloutState {
  param([System.IO.FileInfo]$File)
  return @{
    File=$File.FullName; Offset=[long]0; LineStart=[long]0; MarkerTail=''; HasMarker=$false; FinalFields=0
    Created=$File.CreationTimeUtc; HistoryEnd=$File.Length
    ThreadId=$null; ParentThreadId=$null; IsSubagent=$false; MetaKnown=$false; FirstOwnOrdinal=0
    TurnId=$null; RootTurnId=$null; StartedAt=$null; Active=$false; LiveStart=$false; Phase='unverified'
    Questions=[System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    ModifiedAt=[datetime]::MinValue; Backlog=($File.Length -gt 0)
  }
}

function Get-TaskTurnKey {
  param([string]$ThreadId, [string]$TurnId)
  if (-not $ThreadId -or -not $TurnId) { return $null }
  return ($ThreadId.Length.ToString() + ':' + $ThreadId + $TurnId)
}

function Update-TaskQuestions {
  param([hashtable]$FileState, $Record, [bool]$Historical)
  $questions=$FileState.Questions
  foreach ($update in (Get-TaskWaitUpdates -Record $Record)) {
    $id=$update.CallId
    if (-not $id) { continue }
    $question=$null
    $exists=$questions.TryGetValue($id, [ref]$question)
    switch ($update.Action) {
      'openSync' {
        if (-not $exists) { $questions[$id]=@{ Visible=$true; Remaining=$null } }
      }
      'queueAsync' {
        if (-not $exists -and $update.QuestionCount -gt 0) {
          $remaining=[System.Collections.Generic.HashSet[int]]::new()
          for ($i=0; $i -lt $update.QuestionCount; $i++) { [void]$remaining.Add($i) }
          $questions[$id]=@{ Visible=$false; Remaining=$remaining; TurnId=$FileState.TurnId; DeliveredLive=$false }
        }
      }
      'toolResult' {
        if (-not $exists) { continue }
        if ($null -ne $question.Remaining -and $update.Accepted) {
          $question.Visible=$true
          if (-not $Historical) { $question.DeliveredLive=$true }
        }
        else { [void]$questions.Remove($id) }
      }
      'resolvePart' {
        if ($exists -and $null -ne $question.Remaining) {
          [void]$question.Remaining.Remove($update.QuestionIndex)
          if ($question.Remaining.Count -eq 0) { [void]$questions.Remove($id) }
        }
      }
    }
  }
}

function Close-TurnQuestions {
  param([hashtable]$FileState)
  # Desktop answer cards can be answered in the next turn. Preserve only
  # delivered asynchronous cards that were observed during this pet session.
  foreach ($id in @($FileState.Questions.Keys)) {
    if (-not $FileState.Questions[$id].DeliveredLive) { [void]$FileState.Questions.Remove($id) }
  }
}

function Read-TaskEvent {
  param([hashtable]$FileState, [string]$Line, [bool]$Historical)
  # Ignore token snapshots and unrelated events before deserializing the payload.
  if ($Line.IndexOf('"session_meta"',[StringComparison]::OrdinalIgnoreCase) -lt 0) {
    if ($Line.IndexOf('"event_msg"',[StringComparison]::OrdinalIgnoreCase) -ge 0) {
      if ($Line -notmatch '"(task_started|task_complete|turn_aborted|task_aborted|user_message|item_completed)"') { return }
    } elseif ((-not $FileState.Active -and -not $FileState.Questions.Count) -or
        $Line.IndexOf('"response_item"',[StringComparison]::OrdinalIgnoreCase) -lt 0) { return }
  }
  try { $record=$Line | ConvertFrom-Json -ErrorAction Stop } catch { return }
  $payload=$record.payload
  if ($record.type -eq 'session_meta') {
    # A fork can include the parent's header and turns after its own header.
    if ($FileState.MetaKnown) { return }
    $FileState.ThreadId=[string]$(if ($payload.id) { $payload.id } else { $payload.session_id })
    $FileState.ParentThreadId=[string]$payload.parent_thread_id
    if (-not $FileState.ParentThreadId -and $payload.source.subagent.thread_spawn.parent_thread_id) { $FileState.ParentThreadId=[string]$payload.source.subagent.thread_spawn.parent_thread_id }
    $FileState.IsSubagent=[bool]($FileState.ParentThreadId -or
      ($payload.source -is [string] -and $payload.source -in @('subagent','agent')) -or
      ($payload.source -and $payload.source -isnot [string] -and $payload.source.PSObject.Properties['subagent']))
    $FileState.MetaKnown=$true
    if ($payload.subagent_history_start_ordinal -is [ValueType]) { $FileState.FirstOwnOrdinal=[long]$payload.subagent_history_start_ordinal }
    return
  }
  if ($FileState.FirstOwnOrdinal -and $null -ne $record.ordinal -and $record.ordinal -lt $FileState.FirstOwnOrdinal) { return }
  if ($record.type -eq 'event_msg') {
    if ($payload.type -eq 'task_started') {
      if (-not $Historical -and (-not $FileState.Active -or $payload.turn_id -ne $FileState.TurnId)) {
        $script:TaskActivity.StoreNeedsRefresh=$true
      }
      if ($payload.turn_id -ne $FileState.TurnId) { Close-TurnQuestions $FileState }
      $FileState.TurnId=[string]$payload.turn_id
      $FileState.RootTurnId=[string]$payload.root_turn_id
      try { $FileState.StartedAt=[DateTimeOffset]::Parse([string]$(if ($payload.started_at) { $payload.started_at } else { $record.timestamp })).UtcDateTime } catch { $FileState.StartedAt=$null }
      $FileState.Active=$true; $FileState.LiveStart=(-not $Historical); $FileState.Phase='thinking'
    } elseif ($payload.type -in @('task_complete','turn_aborted','task_aborted')) {
      # A replayed completion for an older turn cannot close a newer live turn.
      if (-not $payload.turn_id -or -not $FileState.TurnId -or $payload.turn_id -eq $FileState.TurnId -or
          ($payload.root_turn_id -and $payload.root_turn_id -eq $FileState.RootTurnId)) {
        if (-not $Historical) { $script:TaskActivity.StoreNeedsRefresh=$true }
        $turnKey=Get-TaskTurnKey -ThreadId $FileState.ThreadId -TurnId $FileState.TurnId
        if ($turnKey -and (-not $payload.turn_id -or $payload.turn_id -eq $FileState.TurnId)) {
          $state=$script:TaskActivity
          $firstTerminal=$false
          # Deduplicate only events observed after the initial history scan.
          # Old terminal records must not grow a lifetime-sized startup cache.
          if (-not $Historical) { $firstTerminal=$state.TerminalTurns.Add($turnKey) }
          $wasObserved=$state.ObservedPrimaryTurns.Remove($turnKey)
          # Only an explicit, newly read completion of a previously confirmed
          # primary turn can celebrate. A final message alone is not success.
          if ($payload.type -eq 'task_complete' -and -not $Historical -and $firstTerminal -and $wasObserved -and
              $payload.turn_id -eq $FileState.TurnId -and $FileState.MetaKnown -and -not $FileState.IsSubagent) {
            $state.PendingCompletions[$turnKey]=@{ ThreadId=$FileState.ThreadId; TurnId=$FileState.TurnId }
          } elseif ($payload.type -ne 'task_complete') {
            $state.PendingCompletions.Remove($turnKey)
          }
        }
        if ($payload.type -eq 'task_complete') { Close-TurnQuestions $FileState } else { $FileState.Questions.Clear() }
        $FileState.Active=$false; $FileState.LiveStart=$false
        $FileState.Phase=$(if ($payload.type -eq 'task_complete') { 'completed' } else { 'interrupted' })
      }
    } elseif ($payload.type -eq 'user_message' -and $FileState.Questions.Count -and
              ([string]$payload.message).TrimStart() -notlike '<send_user_message_question_reply>*') {
      foreach ($id in @($FileState.Questions.Keys)) {
        $origin=$FileState.Questions[$id].TurnId
        if ($origin -and $origin -ne $FileState.TurnId) { [void]$FileState.Questions.Remove($id) }
      }
    } elseif ($payload.type -eq 'item_completed' -and $FileState.Active) {
      if ($payload.item.type -in @('Reasoning','reasoning')) { $FileState.Phase='thinking' }
    }
    return
  }
  if ($record.type -eq 'response_item' -and (($FileState.Active -and $payload.type -eq 'function_call') -or $FileState.Questions.Count)) {
    Update-TaskQuestions -FileState $FileState -Record $record -Historical $Historical
  }
  if ($record.type -eq 'response_item' -and $FileState.Active) {
    if ($payload.type -in @('function_call','custom_tool_call')) { $FileState.Phase='working' }
    elseif ($payload.type -in @('function_call_output','custom_tool_call_output','reasoning')) { $FileState.Phase='thinking' }
    elseif ($payload.type -in @('message','agent_message') -and $payload.role -eq 'assistant' -and $payload.channel -eq 'final') {
      Close-TurnQuestions $FileState
      $FileState.Active=$false; $FileState.LiveStart=$false; $FileState.Phase='completed'
    }
  }
}

# Snapshot each initial EOF once. A turn appended during a long initial read
# must be processed as live, even if that file has not reached the queue head.
function Update-TaskReadQueue {
  $state=$script:TaskActivity
  $files=Get-RolloutSnapshot -Directory $state.SessionsDir
  $history=[Collections.Generic.List[IO.FileInfo]]::new()
  $queue=$state.PendingReads
  $queue.Clear()
  foreach ($file in $files) {
    $path=$file.FullName
    $entry=$state.Files[$path]
    if (-not $entry -or $entry.Created -ne $file.CreationTimeUtc -or
        $file.Length -lt $entry.Offset -or $file.Length -lt $entry.HistoryEnd) {
      $entry=New-TaskRolloutState -File $file
      $state.Files[$path]=$entry
      if ($null -ne $state.RolloutFiles) { $state.StoreNeedsRefresh=$true }
    }
    $entry.Backlog=$file.Length -gt $entry.Offset
    if (-not $entry.Backlog) { continue }
    if ($entry.Offset -ge $entry.HistoryEnd) { $queue.Enqueue($file) }
    else { $history.Add($file) }
  }
  # Changes to caught-up sessions come before old backlog, newest first.
  foreach ($file in $history) { $queue.Enqueue($file) }
  # Newly discovered paths have already been added. A larger cache now
  # means at least one old path vanished, even for a same-size rename.
  if ($state.Files.Count -gt $files.Length) {
    $removed=[Collections.Generic.HashSet[string]]::new([string[]]$state.Files.Keys,[StringComparer]::OrdinalIgnoreCase)
    if ($files.Length) { $removed.ExceptWith([string[]]$files.FullName) }
    foreach ($path in $removed) { $state.Files.Remove($path) }
    $state.StoreNeedsRefresh=$true
  }
  $state.RolloutFiles=$files
}

# Scan only the current fragment of a split or oversized record. A match
# permits a full parse when LF arrives; the matcher never changes task state.
function Find-TaskLineMarker {
  param([hashtable]$Entry, [byte[]]$Bytes, [int]$Start, [int]$Count)
  if ($Entry.HasMarker -or -not $Count) { return }
  # Base64 blocks have no JSON quotes. Preserve only a bounded overlap so
  # a property or call ID straddling two slices is still recognized.
  if ($Count -gt 256 -and [Array]::IndexOf($Bytes,[byte]34,$Start,$Count) -lt 0 -and
      -not $Entry.Questions.Count) {
    $Entry.MarkerTail=''
    return
  }
  $fragment=$Entry.MarkerTail+[Text.Encoding]::UTF8.GetString($Bytes,$Start,$Count)
  $Entry.MarkerTail=$fragment.Substring([Math]::Max(0,$fragment.Length-256))
  if ($fragment -match '"type"\s*:\s*"(session_meta|task_started|task_complete|turn_aborted|task_aborted)"' -or
      $fragment -match '"name"\s*:\s*"request_user_input(_async)?"') {
    $Entry.HasMarker=$true
  }
  # Long final answers may be the only terminal signal if SQLite is offline.
  # Fields may occur in any order across slices. Admission only permits the
  # normal JSON parser to inspect the complete record; it cannot end a turn.
  if (-not $Entry.HasMarker -and $Entry.Active) {
    if ($fragment -match '"type"\s*:\s*"(agent_)?message"') { $Entry.FinalFields=$Entry.FinalFields -bor 1 }
    if ($fragment -match '"role"\s*:\s*"assistant"') { $Entry.FinalFields=$Entry.FinalFields -bor 2 }
    if ($fragment -match '"channel"\s*:\s*"final"') { $Entry.FinalFields=$Entry.FinalFields -bor 4 }
    if ($Entry.FinalFields -eq 7) { $Entry.HasMarker=$true }
  }
  if (-not $Entry.HasMarker -and $Entry.Questions.Count) {
    # Ignore unrelated tool output even while another call is waiting.
    if ($fragment.Contains('send_user_message_question_reply')) { $Entry.HasMarker=$true }
    elseif ($fragment -match '"call_id"\s*:\s*"([^"\\]+)"') {
      $Entry.HasMarker=$Entry.Questions.ContainsKey($Matches[1])
    }
  }
}

function Read-TaskRolloutDelta {
  param([IO.FileInfo]$File, [hashtable]$Entry, [int]$MaxBytes, [Diagnostics.Stopwatch]$Clock)
  $state=$script:TaskActivity
  $historical=$Entry.Offset -lt $Entry.HistoryEnd
  $end=if ($historical) { $Entry.HistoryEnd } else { $File.Length }
  $count=[int][Math]::Min([long]$MaxBytes,$end-$Entry.Offset)
  if ($count -le 0) { return }
  $stream=$null
  $bytes=$state.ReadBytes
  $start=0
  try {
    $stream=[IO.File]::Open($File.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
    if ($stream.Length -lt $File.Length) { return }
    $stream.Position=$Entry.Offset
    $read=$stream.Read($bytes,0,$count)
    if ($read -le 0) { return }

    while ($start -lt $read) {
      $lf=[Array]::IndexOf($bytes,[byte]10,$start,$read-$start)
      if ($lf -lt 0) {
        Find-TaskLineMarker $Entry $bytes $start ($read-$start)
        $start=$read
        break
      }
      $size=$Entry.Offset+$lf-$Entry.LineStart
      $line=$null
      # 24 KiB also covers the original 8192 UTF-16 character limit for
      # multibyte text. Large unrelated rows never become a single string.
      if ($size -gt 24576) { Find-TaskLineMarker $Entry $bytes $start ($lf-$start) }
      if ($size -le 24576 -or $Entry.HasMarker) {
        if ($Entry.LineStart -eq $Entry.Offset+$start) {
          $line=[Text.Encoding]::UTF8.GetString($bytes,$start,$lf-$start)
        } else {
          # Reconstruct split UTF-8 directly from its original byte range.
          $stream.Position=$Entry.LineStart
          $record=[byte[]]::new($size)
          if ($stream.Read($record,0,$size) -ne $size) { break }
          $line=[Text.Encoding]::UTF8.GetString($record)
        }
      }
      $start=$lf+1
      $Entry.LineStart=$Entry.Offset+$start
      $Entry.MarkerTail=''
      $Entry.HasMarker=$false
      $Entry.FinalFields=0
      if ($line) {
        try { Read-TaskEvent -FileState $Entry -Line $line.TrimEnd([char]13) -Historical $historical } catch { }
      }
      if ($Clock.ElapsedMilliseconds -ge 10) { break }
    }
  } finally {
    if ($stream) { $stream.Dispose() }
    $Entry.Offset+=$start
    $Entry.Backlog=$Entry.Offset -lt $File.Length
    if ($start) { $Entry.ModifiedAt=$File.LastWriteTimeUtc }
  }
}

function Invoke-TaskReadSlice {
  param([int]$MaxBytes=262144)
  $state=$script:TaskActivity
  $queue=$state.PendingReads
  $remaining=[Math]::Min($MaxBytes,$state.ReadBytes.Length)
  $clock=[Diagnostics.Stopwatch]::StartNew()
  while ($queue.Count -and $remaining -gt 0) {
    $file=$queue.Peek()
    $entry=$state.Files[$file.FullName]
    $before=$entry.Offset
    try { Read-TaskRolloutDelta -File $file -Entry $entry -MaxBytes $remaining -Clock $clock }
    catch { [void]$queue.Dequeue(); continue }
    $consumed=$entry.Offset-$before
    # File locked or replaced? Retry on the next normal poll, never spin.
    if (-not $entry.Backlog -or $consumed -le 0) { [void]$queue.Dequeue() }
    $remaining-=$consumed
    if ($clock.ElapsedMilliseconds -ge 10) { break }
  }
}

function Update-TaskActivity {
  $existing=Get-Variable -Name TaskActivity -Scope Script -ErrorAction SilentlyContinue
  if (-not $existing -or -not $existing.Value) { Initialize-TaskActivity }
  $state=$script:TaskActivity; $now=[datetime]::UtcNow
  Update-TaskWaitStatus -State $state
  if (-not $state.Runtime -or ($now-$state.LastRuntimeAt).TotalSeconds -ge 5 -or $state.RuntimeReader) {
    try { $state.Runtime=Get-TaskRuntime } catch { $state.Runtime=[pscustomobject]@{ Running=$false; StartedAt=$null } }
    $state.LastRuntimeAt=$now
  }
  # A failed enumeration must not masquerade as deletion of every session.
  try { Update-TaskReadQueue } catch { $state.PendingReads.Clear() }
  if ($state.PendingReads.Count) { Invoke-TaskReadSlice }
  Update-TaskStore
  $byThread=@{}
  foreach ($fileState in $state.Files.Values) {
    if ($fileState.MetaKnown -and $fileState.ThreadId -and (-not $byThread.ContainsKey($fileState.ThreadId) -or $fileState.ModifiedAt -gt $byThread[$fileState.ThreadId].ModifiedAt)) { $byThread[$fileState.ThreadId]=$fileState }
  }
  $active=@{}; $phase='idle'; $unverified=$false; $waitingForUser=$false
  if ($state.Runtime.Running) {
    $liveWait=@()
    if (($now-$state.LastWaitSnapshotAt).TotalSeconds -le 5) { $liveWait=$state.WaitingThreads }
    # Merge local, persisted and live IDs in linear time on the window thread.
    $threadIds=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $threadIds.UnionWith([string[]]$byThread.Keys)
    $threadIds.UnionWith([string[]]$state.StoreRows.Keys)
    if ($liveWait.Count) { $threadIds.UnionWith([string[]]$liveWait) }
    foreach ($threadId in $threadIds) {
      $local=$byThread[$threadId]; $row=$state.StoreRows[$threadId]
      if ($row -and $row.archived) { continue }
      $running=$false; $known=$false
      if ($state.StoreAvailable -and $row) {
        $known=$true
        $running=$row.status -eq 'inProgress'
        # An old persisted inProgress turn from an earlier desktop lifetime is
        # unverified, rather than an eternal busy indicator after a restart.
        if ($running -and $state.Runtime.StartedAt -and $row.started_at) {
          $started=[DateTimeOffset]::FromUnixTimeSeconds([long]$row.started_at).UtcDateTime
          if ($started -lt ([datetime]$state.Runtime.StartedAt).ToUniversalTime()) { $running=$false; $known=$false; $unverified=$true }
        }
        if ($local -and $local.TurnId -eq $row.turn_id -and -not $local.Active) { $running=$false }
      }
      if ($local -and $local.Active -and $local.LiveStart -and
          (-not $known -or -not $row -or $local.TurnId -ne $row.turn_id)) { $running=$true }
      if ($liveWait -contains $threadId) { $running=$true; $waitingForUser=$true }
      if ($local -and -not $local.Backlog -and $local.Questions.Count -and
          (-not $row -or $row.status -notin @('failed','interrupted','cancelled','canceled'))) {
        foreach ($question in $local.Questions.Values) {
          if ($question.DeliveredLive) { $waitingForUser=$true; break }
        }
      }
      if (-not $running) {
        if ($local -and $local.Active -and -not $known) { $unverified=$true }
        continue
      }
      # A later answer may be in the same still-unread chunk of a large rollout.
      if ($local -and $local.Active -and -not $local.Backlog -and
          ($local.LiveStart -or ($state.StoreAvailable -and $row -and $row.turn_id -eq $local.TurnId)) -and
          @($local.Questions.Values | Where-Object { $_.Visible }).Count) { $waitingForUser=$true }
      $isSubagent=($local -and $local.IsSubagent) -or ($row -and $row.is_subagent)
      if (-not $isSubagent) {
        $observedTurnId=$(if ($local -and $local.Active -and $local.TurnId -and
          ($local.LiveStart -or -not $row -or $row.turn_id -eq $local.TurnId)) { $local.TurnId } elseif ($row) { [string]$row.turn_id } else { $null })
        $turnKey=Get-TaskTurnKey -ThreadId $threadId -TurnId $observedTurnId
        if ($turnKey -and -not $state.TerminalTurns.Contains($turnKey)) { [void]$state.ObservedPrimaryTurns.Add($turnKey) }
      }
      $rootId=$threadId
      if ($isSubagent) {
        $parent=$(if ($local -and $local.ParentThreadId) { $local.ParentThreadId } elseif ($row) { [string]$row.parent_thread_id } else { '' })
        $seen=@{}
        while ($parent -and -not $seen.ContainsKey($parent)) {
          $seen[$parent]=$true; $rootId=$parent
          $ancestor=$byThread[$parent]; $ancestorRow=$state.StoreRows[$parent]
          $parent=$(if ($ancestor -and $ancestor.ParentThreadId) { $ancestor.ParentThreadId } elseif ($ancestorRow -and $ancestorRow.parent_thread_id) { [string]$ancestorRow.parent_thread_id } else { '' })
        }
      }
      $taskPhase=$(if ($local -and $local.Active) { $local.Phase } else { 'working' })
      $taskId=$(if ($local -and $local.TurnId) { $local.TurnId } elseif ($row) { [string]$row.turn_id } else { $null })
      if (-not $active.ContainsKey($rootId) -or $taskPhase -eq 'working') { $active[$rootId]=@{ Phase=$taskPhase; TaskId=$taskId } }
    }
  }
  if ($waitingForUser) { $phase='waiting' }
  elseif ($active.Count) {
    $phase=$(if (@($active.Values | Where-Object { $_.Phase -eq 'working' }).Count) { 'working' } else { 'thinking' })
  } elseif (-not $state.StoreAvailable -or $unverified) { $phase='unverified' }
  $taskId=$null
  if ($active.Count -eq 1) { $taskId=@($active.Values)[0].TaskId }
  $completedNow=$false
  if ($state.Runtime.Running -and $active.Count -eq 0 -and -not $waitingForUser) {
    foreach ($completion in $state.PendingCompletions.Values) {
      $row=$state.StoreRows[$completion.ThreadId]
      if ($row -and ($row.is_subagent -or $row.archived)) { continue }
      if ($state.StoreAvailable -and $row -and $row.turn_id -eq $completion.TurnId -and
          $row.status -in @('failed','interrupted','cancelled','canceled')) { continue }
      $completedNow=$true
    }
  }
  # A completion while another task is still busy is discarded, never delayed.
  $state.PendingCompletions.Clear()
  $state.Result=[pscustomobject]@{ IsBusy=($active.Count -gt 0); WaitingForUser=$waitingForUser; ActiveCount=$active.Count; Phase=$phase; TaskId=$taskId; CompletedNow=$completedNow }
  return $state.Result
}
