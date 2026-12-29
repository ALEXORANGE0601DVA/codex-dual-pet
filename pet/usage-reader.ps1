# Only metadata and token totals are exposed. History is process-local.
. (Join-Path $PSScriptRoot 'rollout-files.ps1')
function New-UsageState {
  param([string]$File)
  return @{
    File = $File; Offset = 0L; Length = 0L; Created = 0L; Modified = 0L; Anchor = ''; Backlog = $false
    LineStart = 0L; Carry = ''; HasMarker = $false
    Requests = 0L; Input = 0L; Cached = 0L; Output = 0L; Reasoning = 0L; Recent = @()
    LastTotal = $null; Cacheable = $true
    SeenEvents = [System.Collections.Generic.HashSet[string]]::new()
  }
}

function Initialize-UsageReader {
  $current = Get-Variable -Name Usage -Scope Script -ErrorAction SilentlyContinue
  if ($current -and $current.Value -is [hashtable] -and $current.Value.ContainsKey('Backlog')) { return }
  $script:Usage = New-UsageState
  $script:UsageHistory = [ordered]@{}
  $script:UsageMetadata = @{}
  $script:UsageBuffer = [byte[]]::new(131072)
}

function Reset-UsageReader {
  param([string]$File)
  if ($File) { $script:UsageHistory.Remove($File) }
  $script:Usage = New-UsageState -File $File
}

function Select-UsageState {
  param([string]$File)
  if ($script:Usage.File -eq $File) { return }
  $next = $script:UsageHistory[$File]
  $script:UsageHistory.Remove($File)
  $previous = $script:Usage
  # Two inactive readers plus the current one. Never trim deduplication
  # history on a live reader: oversized readers are rebuilt on re-entry.
  if ($previous.File -and $previous.Cacheable -and $previous.SeenEvents.Count -le 4096 -and
      $script:UsageMetadata[$previous.File].Classification -eq 'primary' -and [IO.File]::Exists($previous.File)) {
    if ($script:UsageHistory.Count -ge 2) { $script:UsageHistory.RemoveAt(0) }
    $script:UsageHistory[$previous.File] = $previous
  }
  if ($next) { $script:Usage = $next } else { Reset-UsageReader -File $File }
}

function Get-RolloutClassification {
  param([System.IO.FileInfo]$File)
  $cached = $script:UsageMetadata[$File.FullName]
  if ($cached -and $cached.Created -eq $File.CreationTimeUtc.Ticks) {
    if ($File.Length -eq $cached.Length -and $File.LastWriteTimeUtc.Ticks -eq $cached.Modified) {
      return $cached.Classification
    }
    if ($File.Length -gt $cached.Length -and $cached.Classification -ne 'unknown') {
      $cached.Length = $File.Length
      $cached.Modified = $File.LastWriteTimeUtc.Ticks
      return $cached.Classification
    }
  }
  $classification = 'unknown'
  $stream = $null; $reader = $null
  try {
    $stream = [System.IO.File]::Open($File.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $reader = New-Object System.IO.StreamReader($stream)
    # session_meta is the first record. A bounded header read avoids scanning history.
    $buffer = [char[]]::new(4096)
    $header = [Text.StringBuilder]::new()
    while ($header.Length -lt 1048576 -and ($n = $reader.Read($buffer, 0, $buffer.Length)) -gt 0) {
      $end = [Array]::IndexOf($buffer, [char]10, 0, $n)
      if ($end -ge 0) { [void]$header.Append($buffer, 0, $end); break }
      [void]$header.Append($buffer, 0, $n)
    }
    $line = $header.ToString()
    if ($line -and $line.Length -le 1048576) {
      $record = $line | ConvertFrom-Json -ErrorAction Stop
      if ($record.type -eq 'session_meta') {
        $payload = $record.payload
        $source = $payload.source
        $isSubagent = $null -ne $payload.parent_thread_id -or
          ($source -isnot [string] -and $source -and $null -ne $source.PSObject.Properties['subagent']) -or
          ($source -is [string] -and $source -eq 'subagent')
        if ($isSubagent) { $classification = 'subagent' } else { $classification = 'primary' }
      }
    }
  } catch { return 'unknown' } finally {
    if ($reader) { $reader.Dispose() } elseif ($stream) { $stream.Dispose() }
  }
  if ($script:UsageMetadata.Count -ge 128) { $script:UsageMetadata.Clear() }
  $script:UsageMetadata[$File.FullName] = @{
    Classification = $classification; Length = $File.Length
    Created = $File.CreationTimeUtc.Ticks; Modified = $File.LastWriteTimeUtc.Ticks
  }
  return $classification
}

function Get-NewestRolloutFile {
  param([System.IO.FileInfo[]]$RolloutFiles)
  Initialize-UsageReader
  $fallback = $null
  try {
    # A supplied snapshot is already sorted; an empty list is a valid scan.
    if ($null -eq $RolloutFiles) {
      $RolloutFiles = Get-RolloutSnapshot -Directory $script:SessionsDir
    }
    foreach ($file in $RolloutFiles) {
      $classification = Get-RolloutClassification -File $file
      if ($classification -eq 'primary') { return $file.FullName }
      if ($classification -eq 'unknown' -and -not $fallback) { $fallback = $file.FullName }
    }
  } catch { }
  return $fallback
}

function ConvertTo-UsageNumbers {
  param($Value)
  if (-not $Value) { return $null }
  $result = @{}
  foreach ($pair in @(@('Input', 'input_tokens'), @('Cached', 'cached_input_tokens'), @('Output', 'output_tokens'), @('Reasoning', 'reasoning_output_tokens'))) {
    $number = [long]0
    if ($null -ne $Value.($pair[1])) {
      if (-not [long]::TryParse([string]$Value.($pair[1]), [ref]$number) -or $number -lt 0) { return $null }
    }
    $result[$pair[0]] = $number
  }
  # Cached input is a subset of input; reasoning output is a subset of output.
  $result.Cached = [Math]::Min($result.Cached, $result.Input)
  $result.Reasoning = [Math]::Min($result.Reasoning, $result.Output)
  return $result
}

function Add-UsageDelta {
  param([hashtable]$Delta, [string]$Timestamp)
  if (($Delta.Input + $Delta.Output + $Delta.Cached + $Delta.Reasoning) -le 0) { return }
  foreach ($name in @('Input', 'Cached', 'Output', 'Reasoning')) { $script:Usage[$name] += [long]$Delta[$name] }
  $script:Usage.Requests++
  $at = [datetime]::MinValue
  try { $at = [DateTimeOffset]::Parse($Timestamp, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime } catch { }
  if ($at -ne [datetime]::MinValue -and $Delta.Output -gt 0) {
    $script:Usage.Recent += [pscustomobject]@{ t = $at; output = [long]$Delta.Output }
    if ($script:Usage.Recent.Count -gt 500) { $script:Usage.Recent = @($script:Usage.Recent[-500..-1]) }
  }
}

function Get-UsageEventSignature {
  param($Record, [hashtable]$Numbers)
  $payload = $Record.payload
  $id = $payload.request_id
  if (-not $id) { $id = $payload.id }
  if (-not $id) { $id = $Record.id }
  if (-not $id) { $id = [string]$Record.timestamp }
  if (([string]$id).Length -gt 256) { $script:Usage.Cacheable = $false }
  return ([string]$id + '|' + $Numbers.Input + '|' + $Numbers.Cached + '|' + $Numbers.Output + '|' + $Numbers.Reasoning)
}

function Read-UsageEvent {
  param([string]$Line)
  try { $record = $Line | ConvertFrom-Json -ErrorAction Stop } catch { return }
  if ($record.type -ne 'event_msg') { return }
  # ConvertFrom-Json can return a DateTime. A normal string cast loses both
  # the zone and subsecond precision used by the no-ID deduplication key.
  if ($record.timestamp -is [datetime]) {
    $record.timestamp = $record.timestamp.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
  }
  $payload = $record.payload
  if ($payload.type -eq 'token_count') {
    if (-not $payload.info) { return }
    $total = ConvertTo-UsageNumbers $payload.info.total_token_usage
    if ($total) {
      $delta = @{}
      foreach ($name in @('Input', 'Cached', 'Output', 'Reasoning')) {
        $previous = [long]$script:Usage[$name]
        # Duplicate or stale cumulative snapshots never add their last usage again.
        # Already counted legacy deltas are absorbed by the authoritative total.
        if ($total[$name] -lt $previous) { return }
        $delta[$name] = [long]$total[$name] - $previous
      }
      $script:Usage.LastTotal = $total
      $last = ConvertTo-UsageNumbers $payload.info.last_token_usage
      if ($last) { [void]$script:Usage.SeenEvents.Add((Get-UsageEventSignature -Record $record -Numbers $last)) }
      Add-UsageDelta -Delta $delta -Timestamp ([string]$record.timestamp)
      return
    }
    $numbers = ConvertTo-UsageNumbers $payload.info.last_token_usage
  } elseif ($payload.type -eq 'token_usage_record') {
    $numbers = ConvertTo-UsageNumbers $payload.usage
  } else { return }
  if (-not $numbers) { return }
  $signature = Get-UsageEventSignature -Record $record -Numbers $numbers
  if (-not $script:Usage.SeenEvents.Add($signature)) { return }
  Add-UsageDelta -Delta $numbers -Timestamp ([string]$record.timestamp)
}

# Rollouts are append-only. Check the previous byte boundary as well as
# timestamps, since Windows can reuse a creation time when a file is replaced.
function Get-UsageAnchor {
  param([IO.FileStream]$Stream, [long]$Offset)
  $size = [int][Math]::Min(128L, $Offset)
  if (-not $size) { return '' }
  $bytes = [byte[]]::new($size)
  $Stream.Position = $Offset - $size
  if ($Stream.Read($bytes, 0, $size) -ne $size) { throw 'Incomplete usage boundary.' }
  $hash = [Security.Cryptography.SHA256]::Create()
  try { return [Convert]::ToBase64String($hash.ComputeHash($bytes)) }
  finally { $hash.Dispose() }
}

# Large responses may mention token_count in a tool result. Inspect just the
# envelope before reassembling such a line. Unknown key order still falls
# through to normal JSON parsing so a large real usage event is not discarded.
function Test-UsageEventHeader {
  param([string]$Header)
  if ($Header -match '^\s*\{[^{}]*?"type"\s*:\s*"([^"\\]+)"' -and $Matches[1] -ne 'event_msg') { return $false }
  if ($Header -match '^\s*\{[^{}]*?"payload"\s*:\s*\{[^{}]*?"type"\s*:\s*"([^"\\]+)"' -and
      $Matches[1] -notin @('token_count','token_usage_record')) { return $false }
  return $true
}

# Store only the byte position and marker suffix of an unfinished line.
# Decode a split event from its original UTF-8 bytes once the LF arrives.
# Long tool output and embedded images never accumulate in cached readers.
function Read-UsageChunk {
  param([IO.FileStream]$Stream, [int]$Count, [int]$BudgetMs)
  if ($BudgetMs) { $clock = [Diagnostics.Stopwatch]::StartNew() }
  $state = $script:Usage
  $Stream.Position = $state.Offset
  $bytes = $script:UsageBuffer
  if ($Count -gt $bytes.Length) { $bytes = [byte[]]::new($Count) }
  $read = $Stream.Read($bytes, 0, $Count)
  if ($read -le 0) { return }
  $next = $Stream.Position
  $lines = [Text.Encoding]::UTF8.GetString($bytes, 0, $read).Split([char]10)
  for ($i = 0; $i -lt $lines.Length; $i++) {
    $line = $lines[$i]
    $partial = $i -eq 0 -and $state.LineStart -lt $state.Offset
    if ($partial) { $line = $state.Carry + $line }
    $hasMarker = ($partial -and $state.HasMarker) -or
      $line.IndexOf('"token_count"', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
      $line.IndexOf('"token_usage_record"', [StringComparison]::OrdinalIgnoreCase) -ge 0
    if ($i -eq $lines.Length - 1) {
      # Retain enough characters to detect a marker split across chunks.
      $state.Carry = $line.Substring([Math]::Max(0, $line.Length - 20))
      $state.HasMarker = $hasMarker
      if (-not $partial) {
        $state.LineStart = $state.Offset + [Array]::LastIndexOf($bytes, [byte]10, $read - 1) + 1
      }
      break
    }
    if (-not $hasMarker) { continue }
    if ($partial) {
      $size = $state.Offset - $state.LineStart + [Array]::IndexOf($bytes, [byte]10)
      if ($size -gt 1MB) {
        $prefix = [byte[]]::new(4096)
        $Stream.Position = $state.LineStart
        $n = $Stream.Read($prefix, 0, $prefix.Length)
        if (-not (Test-UsageEventHeader -Header ([Text.Encoding]::UTF8.GetString($prefix, 0, $n)))) { continue }
      }
      $size = [int]$size
      $record = [byte[]]::new($size)
      $Stream.Position = $state.LineStart
      if ($Stream.Read($record, 0, $size) -ne $size) { throw 'Incomplete usage record.' }
      $line = [Text.Encoding]::UTF8.GetString($record)
    } elseif ($line.Length -gt 1MB -and -not (Test-UsageEventHeader -Header $line.Substring(0,4096))) { continue }
    Read-UsageEvent -Line $line
    if ($BudgetMs -and $clock.ElapsedMilliseconds -ge $BudgetMs) {
      # Dense token records can take longer to parse than to read. Yield at a
      # complete LF boundary, using byte offsets even for multibyte text.
      $consumed = 0
      for ($n = 0; $n -le $i; $n++) {
        $consumed = 1 + [Array]::IndexOf($bytes, [byte]10, $consumed, $read - $consumed)
      }
      $next = $state.Offset + $consumed
      $state.LineStart = $next
      $state.Carry = ''
      $state.HasMarker = $false
      break
    }
  }
  $state.Anchor = Get-UsageAnchor -Stream $Stream -Offset $next
  $state.Offset = $next
}

function Read-UsageFile {
  param([string]$File, [int]$MaxBytes, [int]$BudgetMs)
  $stream = $null
  $script:Usage.Backlog = $false
  try {
    # Do not switch away from a valid snapshot on a sharing violation.
    $stream = [IO.File]::Open($File, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $info = [IO.FileInfo]::new($File)
    $created = $info.CreationTimeUtc.Ticks
    $modified = $info.LastWriteTimeUtc.Ticks
    $length = $stream.Length
    $switching = $script:Usage.File -ne $File
    if ($switching) { Select-UsageState -File $File }
    $state = $script:Usage
    $verify = $switching -or $length -gt $state.Length -or $modified -ne $state.Modified -or $state.Offset -eq $length
    if ($state.Offset -gt 0 -and ($created -ne $state.Created -or $length -lt $state.Length -or
        ($verify -and (Get-UsageAnchor -Stream $stream -Offset $state.Offset) -cne $state.Anchor))) {
      # A replacement can also change a primary into a subagent.
      $script:UsageMetadata.Remove($File)
      Reset-UsageReader -File $File
      if ((Get-RolloutClassification -File $info) -eq 'subagent') { Reset-UsageReader; return }
      $state = $script:Usage
    }
    $state.Created = $created; $state.Modified = $modified; $state.Length = $length
    $count = [int][Math]::Min([long]$MaxBytes, $length - $state.Offset)
    if ($count -gt 0) { Read-UsageChunk -Stream $stream -Count $count -BudgetMs $BudgetMs }
    $state.Backlog = $state.Offset -lt $length
  } catch { $script:Usage.Backlog = $false }
  finally { if ($stream) { $stream.Dispose() } }
}

function Continue-UsageRead {
  param([ValidateRange(1,4194304)][int]$MaxBytes = 131072)
  if ($script:Usage.Backlog) { Read-UsageFile -File $script:Usage.File -MaxBytes $MaxBytes -BudgetMs 8 }
}

function Update-UsageStats {
  param([IO.FileInfo[]]$RolloutFiles, [ValidateRange(1,4194304)][int]$MaxBytes = 4194304, [int]$BudgetMs = 0)
  $file = Get-NewestRolloutFile -RolloutFiles $RolloutFiles
  if ($file) { Read-UsageFile -File $file -MaxBytes $MaxBytes -BudgetMs $BudgetMs; return }
  # A directory error may transiently yield an empty snapshot. Only clear
  # totals when the previous file is confirmed missing or no longer primary.
  if (-not $script:Usage.File) { return }
  $script:Usage.Backlog = $false
  try {
    $null = [IO.File]::GetAttributes($script:Usage.File)
    if ($script:UsageMetadata[$script:Usage.File].Classification -eq 'subagent') { Reset-UsageReader }
  } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
    if ([IO.Directory]::Exists($script:SessionsDir)) { Reset-UsageReader }
  } catch { }
}

Initialize-UsageReader
