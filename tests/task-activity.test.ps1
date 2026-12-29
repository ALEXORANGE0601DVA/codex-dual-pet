param([string]$ModulePath=(Join-Path $PSScriptRoot '..\pet\task-activity.ps1'))
$ErrorActionPreference='Stop'
. $ModulePath
function Assert-Equal($Actual,$Expected,[string]$Label) { if ($Actual -ne $Expected) { throw "$Label expected $Expected received $Actual" } }
function Json-Line($Object) { return ($Object | ConvertTo-Json -Depth 12 -Compress)+"`n" }
function Meta([string]$Id,[string]$Parent='') {
  $payload=@{id=$Id;source='vscode'}
  if ($Parent) { $payload.parent_thread_id=$Parent; $payload.source=@{subagent=@{thread_spawn=@{parent_thread_id=$Parent}}} }
  return Json-Line @{type='session_meta';payload=$payload}
}
function Event([string]$Type,[string]$Turn,[string]$Stamp) { return Json-Line @{type='event_msg';timestamp=$Stamp;payload=@{type=$Type;turn_id=$Turn;root_turn_id=$Turn;started_at=$Stamp}} }
function Row([string]$Thread,[string]$Turn,[string]$Status,[bool]$Child=$false,[string]$Parent='') {
  return [pscustomobject]@{thread_id=$Thread;turn_id=$Turn;status=$Status;started_at=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds();archived=$false;is_subagent=$Child;parent_thread_id=$Parent}
}
function Write-Log([string]$Path,[string]$Text) { [IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($false)) }
function Append-Log([string]$Path,[string]$Text) { [IO.File]::AppendAllText($Path,$Text,[Text.UTF8Encoding]::new($false)) }
function Add-Item($Payload) { Append-Log $main (Json-Line @{type='response_item';payload=$Payload}) }
function Add-QuestionReply([string]$CallId, [int]$Index) {
  $id = ConvertTo-Json -InputObject @('request_user_input_async',$CallId,$Index) -Compress
  $answer = ConvertTo-Json -InputObject @(@{questionItemId=$id;answer='fixture'}) -Compress
  Add-Item @{type='message';role='user';content=@(@{type='input_text';text=('<send_user_message_question_reply>'+$answer+'</send_user_message_question_reply>')})}
}
$fixture=Join-Path $PSScriptRoot ('task-fixture-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
$main=Join-Path $fixture 'rollout-main.jsonl';$second=Join-Path $fixture 'rollout-second.jsonl';$child=Join-Path $fixture 'rollout-child.jsonl'
$script:mockRows=@();$script:storeAvailable=$true;$script:runtimeRunning=$true;$script:runtimeStarted=[datetime]::UtcNow.AddDays(-1)
$store={ [pscustomobject]@{available=$script:storeAvailable;threads=@($script:mockRows)} }
$runtime={ [pscustomobject]@{Running=$script:runtimeRunning;StartedAt=$script:runtimeStarted} }
$stamp=[datetime]::UtcNow.ToString('o')
function Reset-CompletionFixture([string]$InitialEvents='',[object[]]$Rows=@(),[bool]$Available=$true) {
  Write-Log $main ((Meta 'main')+$InitialEvents)
  Write-Log $second (Meta 'second')
  Write-Log $child (Meta 'child' 'main')
  $script:mockRows=$Rows;$script:storeAvailable=$Available
  $script:runtimeRunning=$true;$script:runtimeStarted=[datetime]::UtcNow.AddDays(-1)
  Initialize-TaskActivity -SessionsDirectory $fixture -CodexDirectory $fixture -StoreReader $store -RuntimeReader $runtime
  return Update-TaskActivity
}
function Start-MainTurn([string]$Turn) {
  Append-Log $main (Event 'task_started' $Turn $stamp)
  $script:mockRows=@((Row 'main' $Turn 'inProgress'))
  return Update-TaskActivity
}
try {
  & {
    function Get-PetDesktopProcess {
      param([string[]]$ProcessNames,[string]$PathFilter)
      if ($ProcessNames -eq 'FixtureGUI' -and $PathFilter -eq '*fixture*') {
        return [pscustomobject]@{ StartTime=$script:runtimeStarted }
      }
    }
    Initialize-TaskActivity -SessionsDirectory $fixture -CodexDirectory $fixture -StoreReader $store
    $CodexProcessNames=@('FixtureGUI')
    $CodexPathFilter='*fixture*'
    $gui=Get-TaskRuntime
    Assert-Equal $gui.Running $true 'Runtime must share the GUI monitor process and path filter'
    Assert-Equal $gui.StartedAt $script:runtimeStarted 'Runtime must share the GUI monitor start time'
    $CodexPathFilter='*other*'
    Assert-Equal (Get-TaskRuntime).Running $false 'Rejected desktop reported as running'
  }
  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'interactive'
  Add-Item @{type='message';role='assistant';content=@(@{type='output_text';text='Proceed?'})}
  Add-Item @{type='function_call';name='exec_command';arguments='{"sandbox_permissions":"require_escalated"}';call_id='command'}
  Assert-Equal (Update-TaskActivity).WaitingForUser $false 'Ordinary text and an escalation request alone are not pending approvals'
  $questions='{"questions":[{"title":"A"},{"title":"B"}]}'
  Add-Item @{type='function_call';name='request_user_input_async';arguments=$questions;call_id='ask-one'}
  Assert-Equal (Update-TaskActivity).WaitingForUser $false 'Delivery must succeed before an asynchronous prompt opens'
  Add-Item @{type='function_call_output';call_id='ask-one';output='{"accepted":true}'}
  Assert-Equal (Update-TaskActivity).WaitingForUser $true 'A receipt opens an async question'
  Add-QuestionReply 'wrong-id' 0
  Add-QuestionReply 'ask-one' 1
  Assert-Equal (Update-TaskActivity).WaitingForUser $true 'A different request or a partial reply cannot close both questions'
  Add-Item @{type='function_call';name='request_user_input';arguments=$questions;call_id='sync'}
  Add-QuestionReply 'ask-one' 0
  Assert-Equal (Update-TaskActivity).WaitingForUser $true 'A concurrent prompt stays open'
  Add-Item @{type='function_call_output';call_id='sync';output='fixture'}
  Assert-Equal (Update-TaskActivity).WaitingForUser $false 'The matched result closes a synchronous prompt'
  Add-Item @{type='function_call';name='request_user_input';arguments=$questions;call_id='stop'}
  Assert-Equal (Update-TaskActivity).WaitingForUser $true 'Another prompt can open on the same turn'
  Append-Log $main (Event 'turn_aborted' 'interactive' $stamp)
  Assert-Equal (Update-TaskActivity).WaitingForUser $false 'An interrupted turn clears its prompts'
  $null=Start-MainTurn 'question-card'
  Add-Item @{type='function_call';name='request_user_input_async';arguments=$questions;call_id='card'}
  Add-Item @{type='function_call_output';call_id='card';output='{"accepted":true}'}
  Append-Log $main (Event 'task_complete' 'question-card' $stamp)
  $script:mockRows=@((Row 'main' 'question-card' 'completed'))
  $snapshot=Update-TaskActivity
  Assert-Equal $snapshot.WaitingForUser $true 'Delivered desktop cards can be answered after turn completion'
  Assert-Equal $snapshot.CompletedNow $false 'Do not celebrate while a card is open'
  $null=Start-MainTurn 'answer-card'
  Add-QuestionReply 'card' 0
  Assert-Equal (Update-TaskActivity).WaitingForUser $true 'A cross-turn partial answer keeps its other question'
  Add-QuestionReply 'card' 1
  Assert-Equal (Update-TaskActivity).WaitingForUser $false 'A cross-turn reply clears the delivered card'

  Write-Log $main ((Meta 'main')+(Event 'task_started' 'old-orphan' $stamp))
  $script:mockRows=@((Row 'main' 'newer-completed' 'completed'))
  Initialize-TaskActivity -SessionsDirectory $fixture -CodexDirectory $fixture -StoreReader $store -RuntimeReader $runtime
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'Latest DB completed turn rejects historical orphan started'
  Assert-Equal $result.ActiveCount 0 'No ghost task'
  Assert-Equal $result.CompletedNow $false 'Historical activity never celebrates on startup'

  $script:storeAvailable=$false
  Initialize-TaskActivity -SessionsDirectory $fixture -CodexDirectory $fixture -StoreReader $store -RuntimeReader $runtime
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'Historical unmatched start without authority stays unverified'
  Assert-Equal $result.Phase 'unverified' 'Authority unavailable is explicit'
  $script:storeAvailable=$true

  $partial=Event 'task_started' 'live-turn' $stamp
  Append-Log $main $partial.Substring(0,[int]($partial.Length/2))
  $script:mockRows=@((Row 'main' 'newer-completed' 'completed'))
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'Half line cannot start a task'
  Append-Log $main $partial.Substring([int]($partial.Length/2))
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $true 'New complete start activates immediately before DB catches up'
  Assert-Equal $result.ActiveCount 1 'One primary task'
  Assert-Equal $result.TaskId 'live-turn' 'Only opaque task identifier is returned'
  Append-Log $main (Event 'turn_aborted' 'other-turn' $stamp)
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $true 'Abort for a different turn does not stop current work'
  $script:mockRows=@((Row 'main' 'live-turn' 'inProgress'))
  Append-Log $main (Json-Line @{type='response_item';payload=@{type='function_call';name='fixture';arguments='dummy-secret'}})
  $result=Update-TaskActivity
  Assert-Equal $result.Phase 'working' 'Tool type affects phase without exposing arguments'
  Assert-Equal (($result | ConvertTo-Json -Compress).Contains('dummy-secret')) $false 'No tool content leaves result'

  Write-Log $second ((Meta 'second')+(Event 'task_started' 'second-turn' $stamp))
  Write-Log $child ((Meta 'child' 'main')+(Event 'task_started' 'child-turn' $stamp))
  $script:mockRows=@((Row 'main' 'live-turn' 'inProgress'),(Row 'second' 'second-turn' 'inProgress'),(Row 'child' 'child-turn' 'inProgress' $true 'main'))
  $result=Update-TaskActivity
  Assert-Equal $result.ActiveCount 2 'Multiple primary tasks are counted and child groups with parent'
  Assert-Equal $result.TaskId $null 'Multiple tasks return no arbitrary task identifier'
  Append-Log $second (Event 'task_complete' 'second-turn' $stamp)
  $script:mockRows=@((Row 'main' 'live-turn' 'inProgress'),(Row 'second' 'second-turn' 'completed'),(Row 'child' 'child-turn' 'inProgress' $true 'main'))
  $result=Update-TaskActivity
  Assert-Equal $result.ActiveCount 1 'Completion leaves one parent cluster'
  Assert-Equal $result.CompletedNow $false 'Another primary task suppresses completion feedback'
  Append-Log $main (Event 'turn_aborted' 'live-turn' $stamp)
  $script:mockRows=@((Row 'main' 'live-turn' 'interrupted'),(Row 'second' 'second-turn' 'completed'),(Row 'child' 'child-turn' 'inProgress' $true 'main'))
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $true 'A real running child keeps its parent cluster busy'
  Append-Log $child (Event 'task_complete' 'child-turn' $stamp)
  $script:mockRows=@((Row 'main' 'live-turn' 'interrupted'),(Row 'second' 'second-turn' 'completed'),(Row 'child' 'child-turn' 'completed' $true 'main'))
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'Completion and abort restore idle'
  Assert-Equal $result.CompletedNow $false 'Only a child completion after a parent abort cannot celebrate'

  $script:mockRows=@((Row 'main' 'persisted-before-restart' 'inProgress'))
  $script:mockRows[0].started_at=[DateTimeOffset]::UtcNow.AddHours(-3).ToUnixTimeSeconds()
  $script:runtimeStarted=[datetime]::UtcNow.AddHours(-1)
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'Previous desktop lifetime cannot leave an eternal busy task'
  $script:runtimeRunning=$false
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'A balance helper alone is not a task runtime'

  $result=Reset-CompletionFixture ((Event 'task_started' 'historic' $stamp)+(Event 'task_complete' 'historic' $stamp)) @((Row 'main' 'historic' 'completed'))
  Assert-Equal $result.CompletedNow $false 'Historical completed turns never celebrate'
  Assert-Equal $script:TaskActivity.TerminalTurns.Count 0 'Historical terminal events do not populate the live deduplication cache'
  $result=Reset-CompletionFixture (Event 'task_started' 'already-running' $stamp) @((Row 'main' 'already-running' 'inProgress'))
  Assert-Equal $result.IsBusy $true 'A database-confirmed running turn can be observed on startup'
  Append-Log $main (Event 'task_complete' 'already-running' $stamp)
  $script:mockRows=@((Row 'main' 'already-running' 'completed'))
  $result=Update-TaskActivity
  Assert-Equal $result.CompletedNow $true 'A newly read completion of an observed running turn celebrates'
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'Completion feedback is a one-poll pulse'
  Append-Log $main (Event 'task_complete' 'already-running' $stamp)
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'Duplicate completion cannot celebrate again'
  $null=Start-MainTurn 'already-running'
  Append-Log $main (Event 'task_complete' 'already-running' $stamp)
  $script:mockRows=@((Row 'main' 'already-running' 'completed'))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'Replaying both start and completion cannot rearm a finished turn'

  $null=Reset-CompletionFixture
  $result=Start-MainTurn 'final-before-complete'
  Assert-Equal $result.CompletedNow $false 'Starting a turn is not completion'
  Append-Log $main (Json-Line @{type='response_item';payload=@{type='message';role='assistant';channel='final'}})
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $false 'Assistant final can restore idle before the explicit completion arrives'
  Assert-Equal $result.CompletedNow $false 'Assistant final alone never celebrates'
  Append-Log $main (Event 'task_complete' 'final-before-complete' $stamp)
  $script:mockRows=@((Row 'main' 'final-before-complete' 'completed'))
  Assert-Equal (Update-TaskActivity).CompletedNow $true 'Explicit completion still celebrates after an earlier final record'

  # SQLite may be temporarily unavailable. A complete assistant final can
  # still stop the writing indicator for large replies, never celebrate alone.
  foreach ($type in 'message','agent_message') {
    $null=Reset-CompletionFixture -Available $false
    $turn='large-final-'+$type
    Assert-Equal (Start-MainTurn $turn).IsBusy $true 'Start should be observed without a store'
    $padding='白'*12000
    $unrelated='{"type":"response_item","payload":{"type":"function_call_output","channel":"final","output":"'+$padding+'"}}'
    Append-Log $main $unrelated
    Assert-Equal (Update-TaskActivity).IsBusy $true 'A channel field alone cannot complete a task'
    Assert-Equal $script:TaskActivity.Files[$main].HasMarker $false 'Unrelated long output requested whole-line decoding'
    Append-Log $main ([string][char]10)
    $prefix='{"type":"response_item","payload":{"type":"'+$type+'","role":"assistant","content":[{"type":"output_text","text":"'+$padding+'"}],"chan'
    Append-Log $main $prefix
    Assert-Equal (Update-TaskActivity).IsBusy $true 'An incomplete reply must not end the task'
    Append-Log $main 'nel":"final"}}'
    Assert-Equal (Update-TaskActivity).IsBusy $true 'The final must wait for LF'
    Append-Log $main ([string][char]10)
    $result=Update-TaskActivity
    Assert-Equal $result.IsBusy $false 'A large complete assistant final was missed without SQLite'
    Assert-Equal $result.CompletedNow $false 'A large final alone must not celebrate'
    Append-Log $main (Event 'task_complete' $turn $stamp)
    Assert-Equal (Update-TaskActivity).CompletedNow $true 'Explicit completion must still celebrate once'
    Assert-Equal (Update-TaskActivity).CompletedNow $false 'Completion was replayed'
  }

  foreach ($abort in @('turn_aborted','task_aborted')) {
    $null=Reset-CompletionFixture
    $null=Start-MainTurn $abort
    Append-Log $main (Event $abort $abort $stamp)
    $script:mockRows=@((Row 'main' $abort 'interrupted'))
    Assert-Equal (Update-TaskActivity).CompletedNow $false "$abort never celebrates"
    Append-Log $main (Event 'task_complete' $abort $stamp)
    $script:mockRows=@((Row 'main' $abort 'completed'))
    Assert-Equal (Update-TaskActivity).CompletedNow $false "A late completion cannot turn $abort into success"
  }

  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'current-turn'
  Append-Log $main (Event 'task_complete' 'older-turn' $stamp)
  $result=Update-TaskActivity
  Assert-Equal $result.IsBusy $true 'A stale completion leaves the observed turn busy'
  Assert-Equal $result.CompletedNow $false 'A stale completion does not celebrate'
  Append-Log $main (Event 'task_complete' 'current-turn' $stamp)
  $script:mockRows=@((Row 'main' 'current-turn' 'completed'))
  Assert-Equal (Update-TaskActivity).CompletedNow $true 'The matching live completion celebrates'

  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'db-only'
  $script:mockRows=@((Row 'main' 'db-only' 'completed'))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'A database status change alone is not an explicit completion'
  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'no-terminal-id'
  Append-Log $main (Json-Line @{type='event_msg';payload=@{type='task_complete'}})
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'A completion without a matching turn identifier is ambiguous'
  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'failed-in-store'
  Append-Log $main (Event 'task_complete' 'failed-in-store' $stamp)
  $script:mockRows=@((Row 'main' 'failed-in-store' 'failed'))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'An authoritative failure cannot celebrate as success'
  $null=Reset-CompletionFixture (Event 'task_started' 'unverified-turn' $stamp) @() $false
  Append-Log $main (Event 'task_complete' 'unverified-turn' $stamp)
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'An unverified historical start was never observed as running'
  $null=Reset-CompletionFixture
  Append-Log $main ((Event 'task_started' 'too-fast' $stamp)+(Event 'task_complete' 'too-fast' $stamp))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'A turn never confirmed running cannot celebrate'

  $null=Reset-CompletionFixture
  Append-Log $child (Event 'task_started' 'child-only' $stamp)
  $script:mockRows=@((Row 'child' 'child-only' 'inProgress' $true 'main'))
  $null=Update-TaskActivity
  Append-Log $child (Event 'task_complete' 'child-only' $stamp)
  $script:mockRows=@((Row 'child' 'child-only' 'completed' $true 'main'))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'An observed child turn never triggers primary-task feedback'
  $null=Reset-CompletionFixture
  Write-Log $child (Json-Line @{type='session_meta';payload=@{id='detached-child';source='subagent'}})
  Initialize-TaskActivity -SessionsDirectory $fixture -CodexDirectory $fixture -StoreReader $store -RuntimeReader $runtime
  $null=Update-TaskActivity
  Append-Log $child (Event 'task_started' 'detached-child-turn' $stamp)
  $null=Update-TaskActivity
  Append-Log $child (Event 'task_complete' 'detached-child-turn' $stamp)
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'Plain subagent metadata without a parent or DB row is still a child'

  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'first-of-two'
  Append-Log $second (Event 'task_started' 'second-of-two' $stamp)
  $script:mockRows=@((Row 'main' 'first-of-two' 'inProgress'),(Row 'second' 'second-of-two' 'inProgress'))
  $null=Update-TaskActivity
  Append-Log $main (Event 'task_complete' 'first-of-two' $stamp)
  $script:mockRows=@((Row 'main' 'first-of-two' 'completed'),(Row 'second' 'second-of-two' 'inProgress'))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'Completion while a second main turn runs is suppressed'
  Append-Log $second (Event 'turn_aborted' 'second-of-two' $stamp)
  $script:mockRows=@((Row 'main' 'first-of-two' 'completed'),(Row 'second' 'second-of-two' 'interrupted'))
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'A suppressed completion is not replayed when the remaining turn aborts'

  $null=Reset-CompletionFixture
  $null=Start-MainTurn 'closing-runtime'
  Append-Log $main (Event 'task_complete' 'closing-runtime' $stamp)
  $script:mockRows=@((Row 'main' 'closing-runtime' 'completed'))
  $script:runtimeRunning=$false
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'Runtime disappearance does not celebrate'
  $script:runtimeRunning=$true
  Assert-Equal (Update-TaskActivity).CompletedNow $false 'An ignored completion does not reappear when the runtime returns'

  . (Join-Path (Split-Path $ModulePath -Parent) 'usage-reader.ps1')
  $script:SessionsDir=$fixture
  & {
    $scanImplementation=${function:Get-RolloutSnapshot}
    function Get-RolloutSnapshot {
      param([string]$Directory)
      $script:rolloutScans++
      & $scanImplementation -Directory $Directory
    }
    function TokenCount([int]$Output) {
      return Json-Line @{type='event_msg';timestamp=$stamp;payload=@{type='token_count';info=@{total_token_usage=@{output_tokens=$Output}}}}
    }
    $script:rolloutScans=0
    Write-Log $main ((Meta 'main')+(TokenCount 10))
    Write-Log $second ((Meta 'second')+(TokenCount 20))
    Write-Log $child ((Meta 'child' 'main')+(TokenCount 30))
    [IO.File]::SetLastWriteTimeUtc($main,[datetime]::UtcNow.AddMinutes(-2))
    [IO.File]::SetLastWriteTimeUtc($second,[datetime]::UtcNow.AddMinutes(-1))

    Initialize-TaskActivity -SessionsDirectory $fixture -CodexDirectory $fixture -StoreReader $store -RuntimeReader $runtime
    Update-UsageStats
    Assert-Equal $script:rolloutScans 1 'Standalone usage refresh discovers rollouts'
    $null=Update-TaskActivity
    Update-UsageStats -RolloutFiles $script:TaskActivity.RolloutFiles
    Assert-Equal $script:rolloutScans 2 'Task and usage polls share one directory scan'
    Assert-Equal $script:Usage.File $second 'Usage chooses the newest primary, even when a newer child exists'
    Assert-Equal $script:Usage.Output 20 'Usage keeps the cumulative total after a shared poll'
    Append-Log $second (TokenCount 26)
    Update-UsageStats -RolloutFiles $script:TaskActivity.RolloutFiles
    Assert-Equal $script:rolloutScans 2 'Reading newly appended usage does not require another scan'
    Assert-Equal $script:Usage.Output 26 'Usage consumes new bytes incrementally'

    Remove-Item -LiteralPath $second
    $null=Update-TaskActivity
    Update-UsageStats -RolloutFiles $script:TaskActivity.RolloutFiles
    Assert-Equal $script:rolloutScans 3 'Removing a rollout refreshes the shared list with one scan'
    Assert-Equal $script:Usage.File $main 'Usage switches from the removed rollout to the remaining primary'
    Assert-Equal $script:Usage.Output 10 'Totals reset on a change of rollout'
    Assert-Equal $script:TaskActivity.Files.ContainsKey($second) $false 'Task activity drops the removed file'
    Remove-Item -LiteralPath $main,$child
    $null=Update-TaskActivity
    Update-UsageStats -RolloutFiles $script:TaskActivity.RolloutFiles
    Assert-Equal $script:rolloutScans 4 'An empty shared result does not trigger a fallback scan'
    Assert-Equal $script:TaskActivity.Files.Count 0 'Task activity drops all deleted files'
    Assert-Equal ($script:TaskActivity.RolloutFiles -is [IO.FileInfo[]]) $true 'Empty scan must remain an array'

    # A newly created day is immediately visible. Ties stay deterministic
    # even after the native sort switches algorithms (more than 16 files).
    $day = Join-Path $fixture '2026-12-28'
    [void][IO.Directory]::CreateDirectory($day)
    $paths = @(foreach ($i in 20..1) { Join-Path $day ('rollout-{0:D2}.jsonl' -f $i) })
    $sameTime = [datetime]::UtcNow.AddHours(-4)
    try {
      foreach ($path in $paths) {
        Write-Log $path ((Meta ([IO.Path]::GetFileNameWithoutExtension($path)))+(TokenCount 40))
        [IO.File]::SetLastWriteTimeUtc($path,$sameTime)
      }
      $null=Update-TaskActivity
      $snapshot=$script:TaskActivity.RolloutFiles
      Assert-Equal $snapshot.Length 20 'New nested sessions were not discovered'
      Assert-Equal $snapshot[0].FullName $paths[-1] 'Ties must select a repeatable primary'
      Update-UsageStats -RolloutFiles $snapshot
      Assert-Equal $script:Usage.File $paths[-1] 'Both readers must agree on ties'
      $script:TaskActivity.SessionsDir = Join-Path $fixture 'missing'
      $null=Update-TaskActivity
      Assert-Equal ([object]::ReferenceEquals($snapshot,$script:TaskActivity.RolloutFiles)) $true 'Failed enumeration replaced a valid snapshot'
      Assert-Equal $script:TaskActivity.Files.Count 20 'Failed enumeration discarded task state'
      $script:TaskActivity.SessionsDir=$fixture
      [IO.File]::SetLastWriteTimeUtc($paths[0],$sameTime.AddMinutes(1))
      $null=Update-TaskActivity
      Assert-Equal $script:TaskActivity.RolloutFiles[0].FullName $paths[0] 'Newer modification must outrank the path tie-breaker'
      $beforeRename=$paths[0]
      $renamed=Join-Path $day 'renamed.jsonl'
      [IO.File]::Move($beforeRename,$renamed)
      $paths[0]=$renamed
      $null=Update-TaskActivity
      Assert-Equal $script:TaskActivity.Files.Count 20 'A rename must replace one cached path'
      Assert-Equal $script:TaskActivity.Files.ContainsKey($beforeRename) $false 'Old name survived the scan'
      Assert-Equal $script:TaskActivity.Files.ContainsKey($renamed) $true 'New name missing from the scan'
    } finally {
      foreach ($path in $paths) { [IO.File]::Delete($path) }
      [IO.Directory]::Delete($day)
    }
  }
  'PASS: task lifecycle, concurrent primary+child tasks, safe output, explicit completion feedback and shared rollout scans'
} finally {
  foreach ($file in @($main,$second,$child)) { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file } }
  if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture }
}
