$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. (Join-Path $repo 'pet\task-activity.ps1')
. (Join-Path $repo 'pet\usage-reader.ps1')

function Assert-Read($OK,[string]$Why) { if (-not $OK) { throw $Why } }
function Get-ReadTotal {
  $total=0L
  foreach ($entry in $script:TaskActivity.Files.Values) { $total+=$entry.Offset }
  return $total
}

# Exercise the actual first paint and temporary timer, without opening a window,
# querying an account or scanning the user's sessions.
class PetLayer { static [void] MakeLayered([IntPtr]$Handle) {} }
function New-FakeTimer {
  $timer=[pscustomobject]@{Enabled=$false}
  $timer | Add-Member ScriptMethod Start { $this.Enabled=$true }
  $timer | Add-Member ScriptMethod Stop { $this.Enabled=$false }
  return $timer
}
function Sync-Frame {
  param([switch]$Force)
  if (-not $script:Painted) {
    Assert-Read ($null -eq $script:TaskActivity.RolloutFiles -and -not $script:Usage.File) 'First paint waited for history'
    $script:Painted=$true
  }
}
function Write-PetRuntimeLog {}
function Update-Balance {}
function Write-PetStatus {}
function Update-StatsText {}
function Read-Callback([string]$Target) {
  $call=$ast.Find({ param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
      $node.Expression.Extent.Text -eq $Target -and $node.Member.Value -in @('Add_Shown','Add_Tick') -and $node.Arguments[0] -is [Management.Automation.Language.ScriptBlockExpressionAst]
  },$true)
  if (-not $call) { throw "Missing $Target handler" }
  return $call.Arguments[0].ScriptBlock.GetScriptBlock()
}
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'pet\balance-pet.ps1'),[ref]$tokens,[ref]$errors)
Assert-Read (-not $errors) 'Invalid desktop script'
foreach ($name in 'Update-PetTaskActivity','Update-PetUsage') {
  $fn=$ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name },$true)
  . ([scriptblock]::Create($fn.Extent.Text))
}
# A detail opened with the badge line hidden must still follow the normal
# usage poll. Do not open a second reader or do any real account work.
& {
  $script:State=@{ UsageDetailOpen=$true; ShowStats=$false; Bubble='stale' }
  $script:DetailReads=0
  function Update-PetUsage { $script:DetailReads++ }
  function Get-UsageDetail { "detail-$script:DetailReads" }
  function Sync-Frame {}
  $stats=Read-Callback '$statsTimer'
  & $stats
  Assert-Read ($script:State.Bubble -eq 'detail-1') 'Open usage detail did not refresh'
  $script:State.UsageDetailOpen=$false
  $script:State.Bubble='speech'
  & $stats
  Assert-Read ($script:State.Bubble -eq 'speech') 'Usage refresh overwrote unrelated speech'
}
$shown=Read-Callback '$form'
$drain=Read-Callback '$historyTimer'
$script:FirstHistoryRead=$true
$script:State=@{ShowStats=$true}
$script:Drag=@{Active=$false}
$script:Form=@{Handle=[IntPtr]1}
$animTimer=New-FakeTimer
$taskTimer=New-FakeTimer
$statsTimer=New-FakeTimer
$historyTimer=New-FakeTimer
$watchdogTimer=New-FakeTimer
$script:SessionsDir=Join-Path ([IO.Path]::GetTempPath()) ('pet-queue-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($script:SessionsDir)
$old=Join-Path $script:SessionsDir 'old.jsonl'
$recent=Join-Path $script:SessionsDir 'recent.jsonl'
$live=Join-Path $script:SessionsDir 'live.jsonl'
$lf=[char]10
$priorStart='{"type":"event_msg","payload":{"type":"task_started","turn_id":"historical"}}'+$lf
$priorEnd='{"type":"event_msg","payload":{"type":"task_complete","turn_id":"historical"}}'+$lf
$newStart='{"type":"event_msg","payload":{"type":"task_started","turn_id":"新任务"}}'+$lf
$newEnd='{"type":"event_msg","payload":{"type":"task_complete","turn_id":"新任务"}}'+$lf
$store={ [pscustomobject]@{available=$true;threads=@()} }
$runtime={ [pscustomobject]@{Running=$true;StartedAt=[datetime]::UtcNow.AddDays(-1)} }
try {
  $filler='{"type":"other","payload":"' + ('x' * 1000000) + '"}'+$lf
  $token='{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":12}}}}'+$lf
  [IO.File]::WriteAllText($old,'{"type":"session_meta","payload":{"id":"old"}}'+$lf+$priorStart+$filler+$priorEnd)
  [IO.File]::WriteAllText($recent,'{"type":"session_meta","payload":{"id":"recent"}}'+$lf+$filler+$token)
  [IO.File]::WriteAllText($live,'{"type":"session_meta","payload":{"id":"live"}}'+$lf)
  [IO.File]::SetLastWriteTimeUtc($old,[datetime]::UtcNow.AddHours(-2))
  [IO.File]::SetLastWriteTimeUtc($live,[datetime]::UtcNow.AddHours(-1))
  Initialize-TaskActivity -SessionsDirectory $script:SessionsDir -CodexDirectory $script:SessionsDir -StoreReader $store -RuntimeReader $runtime
  & $shown
  Assert-Read ($script:Painted -and $historyTimer.Enabled -and (Get-ReadTotal) -eq 0) 'Initial paint must precede every history byte'
  & $drain
  Assert-Read ($script:TaskActivity.Files[$recent].Offset -gt 0 -and (Get-ReadTotal) -le 262144) 'Newest file must be first and the global task budget must hold'
  Assert-Read ($script:Usage.Offset -le 131072 -and $script:Usage.Backlog) 'Usage catch-up exceeded its initial slice'
  $script:Drag.Active=$true
  $before=Get-ReadTotal
  & $drain
  Assert-Read ((Get-ReadTotal) -eq $before) 'History work interrupted dragging'
  $script:Drag.Active=$false
  $snapshot=$script:TaskActivity.RolloutFiles
  [IO.File]::AppendAllText($old,$newStart)
  $ticks=0
  while ($historyTimer.Enabled -and $ticks++ -lt 100) {
    $before=Get-ReadTotal
    & $drain
    Assert-Read (((Get-ReadTotal) - $before) -le 262144) 'Read beyond the shared slice budget'
    Assert-Read ([object]::ReferenceEquals($snapshot,$script:TaskActivity.RolloutFiles)) 'A catch-up tick enumerated sessions'
  }
  Assert-Read (-not $historyTimer.Enabled -and -not $script:TaskActivity.PendingReads.Count) 'Temporary polling did not stop'
  Assert-Read ($script:Usage.Output -eq 12 -and -not $script:Usage.Backlog) 'Usage did not catch up'
  Assert-Read (-not $script:TaskActivity.TerminalTurns.Count -and -not $script:TaskActivity.StoreNeedsRefresh) 'Historical task triggered live feedback or a database refresh'
  $result=Update-TaskActivity
  Assert-Read ($result.IsBusy -and $result.TaskId -eq '新任务' -and -not $result.CompletedNow) 'Appended task was mistaken for old history'
  [IO.File]::AppendAllText($old,$newEnd)
  Assert-Read (Update-TaskActivity).CompletedNow 'Newly completed live task did not celebrate'

  # Exercise a live append while its own initial snapshot is still queued.
  [IO.File]::WriteAllText($old,'{"type":"session_meta","payload":{"id":"old"}}'+$lf+$filler+$priorStart+$priorEnd)
  [IO.File]::SetLastWriteTimeUtc($live,[datetime]::UtcNow.AddSeconds(1))
  Initialize-TaskActivity -SessionsDirectory $script:SessionsDir -CodexDirectory $script:SessionsDir -StoreReader $store -RuntimeReader $runtime
  Update-TaskReadQueue
  Invoke-TaskReadSlice -MaxBytes 300
  [IO.File]::AppendAllText($old,$newStart)
  [IO.File]::AppendAllText($live,$newStart)
  [IO.File]::SetLastWriteTimeUtc($old,[datetime]::UtcNow.AddSeconds(2))
  Update-TaskReadQueue
  Assert-Read ($script:TaskActivity.PendingReads.Peek().FullName -eq $live) 'Caught-up live session was blocked by a newer backlog'
  for ($i=0; $i -lt 100 -and $script:TaskActivity.Files[$live].Backlog; $i++) { Invoke-TaskReadSlice -MaxBytes 2 }
  Assert-Read ($script:TaskActivity.Files[$live].TurnId -ceq '新任务') 'Split UTF-8 event was corrupted'
  for ($i=0; $i -lt 20 -and $script:TaskActivity.PendingReads.Count; $i++) { Invoke-TaskReadSlice }
  Assert-Read ($script:TaskActivity.Files[$old].LiveStart -and -not $script:TaskActivity.TerminalTurns.Count) 'Initial EOF moved when history grew'
  [IO.File]::WriteAllText($old,'{"type":"session_meta","payload":{"id":"replacement"}}'+$lf)
  $null=Update-TaskActivity
  Assert-Read ($script:TaskActivity.Files[$old].ThreadId -eq 'replacement') 'Truncated rollout kept the old task'
  [IO.File]::AppendAllText($live,$newEnd)
  $lock = [IO.File]::Open($live,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
  try {
    $null=Update-TaskActivity
    Assert-Read (-not $script:TaskActivity.PendingReads.Count) 'Locked file caused a busy loop'
  } finally { $lock.Dispose() }
  Assert-Read (-not (Update-TaskActivity).IsBusy) 'Unlock was not retried by the next ordinary poll'
  # A soft time limit can end a slice before all bytes have been consumed.
  $dense='{"type":"response_item","payload":{"type":"function_call_output","output":"已完成"}}'+$lf
  [IO.File]::AppendAllText($live,$newStart+($dense*1200)+$newEnd)
  Update-TaskReadQueue
  for ($i=0; $i -lt 100 -and $script:TaskActivity.PendingReads.Count; $i++) { Invoke-TaskReadSlice }
  Assert-Read ($script:TaskActivity.Files[$live].Offset -eq [IO.FileInfo]::new($live).Length -and
      $script:TaskActivity.Files[$live].Phase -eq 'completed') 'Dense records skipped a completion or lost the byte boundary'
  function Read-FixtureQueue([int]$Bytes=262144) {
    Update-TaskReadQueue
    for ($step=0; $step -lt 100 -and $script:TaskActivity.PendingReads.Count; $step++) {
      Invoke-TaskReadSlice -MaxBytes $Bytes
    }
    Assert-Read (-not $script:TaskActivity.PendingReads.Count) 'Fixture stopped advancing'
  }
  # No LF yet: do not retain an entire image or tool response in Carry. The
  # text mentions an input tool but is not itself a request.
  $block='x'*262144
  [IO.File]::AppendAllText($live,'{"type":"response_item","payload":{"type":"function_call_output","call_id":"other","output":"request_user_input ')
  for ($i=0; $i -lt 64; $i++) { [IO.File]::AppendAllText($live,$block) }
  Update-TaskReadQueue
  $entry=$script:TaskActivity.Files[$live]
  for ($i=0; $i -lt 75 -and $script:TaskActivity.PendingReads.Count; $i++) {
    Invoke-TaskReadSlice
    Assert-Read ($entry.MarkerTail.Length -le 256 -and -not $entry.Carry) 'Unfinished row retained an unbounded prefix'
  }
  Assert-Read (-not $entry.Backlog -and -not $entry.HasMarker) 'Unrelated output was mistaken for a live question'
  [IO.File]::AppendAllText($live,'"}}'+$lf+$newStart)
  Update-TaskReadQueue
  $before=[GC]::GetAllocatedBytesForCurrentThread()
  Invoke-TaskReadSlice
  $allocated=[GC]::GetAllocatedBytesForCurrentThread()-$before
  Assert-Read ($allocated -lt 2MB) 'Finishing a 16 MiB unrelated row decoded its entire payload'
  Read-FixtureQueue
  Assert-Read ($entry.Active -and $entry.LiveStart) 'Task after a large ignored row was skipped'
  "PASS: finishing a 16 MiB unrelated record allocated $allocated managed bytes"

  # Force a property name or argument across the stable initial EOF and
  # subsequent scan boundaries. Only a complete line may change the task.
  $padding='鲸'*12000
  $partialStart='{"type":"event_msg","payload":{"notes":"'+$padding+'","type":"task_sta'
  [IO.File]::WriteAllText($live,'{"type":"session_meta","payload":{"id":"long","notes":"'+$padding+'"}}'+$lf+$partialStart)
  Initialize-TaskActivity -SessionsDirectory $script:SessionsDir -CodexDirectory $script:SessionsDir -StoreReader $store -RuntimeReader $runtime
  Read-FixtureQueue
  $entry=$script:TaskActivity.Files[$live]
  Assert-Read ($entry.ThreadId -eq 'long') 'Long session metadata was discarded'
  Assert-Read (-not $entry.Active) 'An unfinished task was opened'
  [IO.File]::AppendAllText($live,'rted","turn_id":"live"}}'+$lf+'{"type":"response_item","payload":{"type":"function_call","arguments":"{\"questions\":[{\"title\":\"'+$padding+'\"}]}","name":"request_user_')
  Read-FixtureQueue
  Assert-Read ($entry.Active -and -not $entry.Questions.Count) 'Long task start or partial input question was mishandled'
  [IO.File]::AppendAllText($live,'input","call_id":"ask"}}'+$lf)
  Read-FixtureQueue
  Assert-Read ($entry.Questions.ContainsKey('ask')) 'Split request marker was lost'
  [IO.File]::AppendAllText($live,'{"type":"response_item","payload":{"type":"function_call_output","call_id":"other","output":"'+$block+'"}}'+$lf)
  Read-FixtureQueue
  Assert-Read ($entry.Questions.ContainsKey('ask')) 'A different tool closed the pending question'
  [IO.File]::AppendAllText($live,'{"type":"response_item","payload":{"type":"function_call_output","output":"'+$padding+'","call_id":"ask"}}'+$lf)
  Read-FixtureQueue 3000
  Assert-Read (-not $entry.Questions.Count) 'Long matching answer did not close the question'
  $async=@{type='response_item';payload=@{type='function_call';name='request_user_input_async';call_id='card';arguments='{"questions":[{"title":"q"}]}'}}
  $receipt=@{type='response_item';payload=@{type='function_call_output';call_id='card';output='{"accepted":true}'}}
  [IO.File]::AppendAllText($live,($async|ConvertTo-Json -Depth 8 -Compress)+$lf+($receipt|ConvertTo-Json -Depth 8 -Compress)+$lf)
  Read-FixtureQueue
  Assert-Read $entry.Questions['card'].DeliveredLive 'Asynchronous prompt failed to open'
  $reply=ConvertTo-Json -InputObject @(@{questionItemId='["request_user_input_async","card",0]';answer=$padding}) -Compress
  $answer=@{type='response_item';payload=@{type='message';role='user';content=@(@{type='input_text';text=('<send_user_message_question_reply>'+$reply+'</send_user_message_question_reply>')})}}
  [IO.File]::AppendAllText($live,($answer|ConvertTo-Json -Depth 8 -Compress)+$lf)
  Read-FixtureQueue 3000
  Assert-Read (-not $entry.Questions.Count) 'Long asynchronous reply was discarded'
  [IO.File]::AppendAllText($live,'{"type":"event_msg","payload":{"type":"task_complete","turn_id":"live","summary":"'+$padding+'"}}'+$lf)
  Read-FixtureQueue 3000
  Assert-Read (-not $entry.Active -and $entry.Phase -eq 'completed') 'Long completion was lost'
  'PASS: first paint, temporary timer, task and usage budgets, stable history boundary, live priority, UTF-8, truncation and locks'
} finally {
  foreach ($path in $old,$recent,$live) { [IO.File]::Delete($path) }
  [IO.Directory]::Delete($script:SessionsDir)
}
