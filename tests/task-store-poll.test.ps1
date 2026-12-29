$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\pet\task-activity.ps1')

function Assert-Poll($Condition, [string]$Message) {
  if (-not $Condition) { throw $Message }
}

function Complete-StorePoll([datetime]$At) {
  $state=$script:TaskActivity
  Assert-Poll $state.StoreProcess 'Expected a task store helper to have started'
  Assert-Poll ($state.StoreProcess.WaitForExit(5000)) 'Task store helper timed out'
  [void]$state.StoreOutput.GetAwaiter().GetResult()
  Update-TaskStore -Now $At.AddMilliseconds(100)
  Assert-Poll (-not $state.StoreProcess) 'Finished helper was not collected'
}

$fixture=Join-Path ([IO.Path]::GetTempPath()) ('pet-store-test-'+[guid]::NewGuid().ToString('n'))
[void][IO.Directory]::CreateDirectory($fixture)
$stateDB=Join-Path $fixture 'state_5.sqlite'
$stateWal=$stateDB+'-wal'
$historyDB=Join-Path $fixture 'thread_history_1.sqlite'
$historyWal=$historyDB+'-wal'
$helper=Join-Path $fixture 'store-helper.mjs'
$answer=Join-Path $fixture 'answer.json'
$fileList=@($stateDB,$stateWal,$historyDB,$historyWal,$helper,$answer)
try {
  [IO.File]::WriteAllText($stateDB,'state')
  [IO.File]::WriteAllText($historyDB,'history')
  [IO.File]::WriteAllText($answer,'{"available":true,"threads":[]}')
  [IO.File]::WriteAllText($helper,@'
import fs from "node:fs";
import path from "node:path";
process.stdout.write(fs.readFileSync(path.join(process.argv[2], "answer.json"), "utf8"));
'@)
  Initialize-TaskActivity -CodexDirectory $fixture
  $state=$script:TaskActivity
  Assert-Poll $state.NodePath 'Expected the Node runtime used by the pet'
  # Exercise the portable Node fallback independently of the OS SQLite version.
  $state.NativeStorePath=$null
  $state.StoreHelper=$helper
  $clock=[datetime]::UtcNow

  Update-TaskStore -Now $clock
  Complete-StorePoll $clock
  Assert-Poll $state.StoreAvailable 'A successful read was not published'
  foreach ($elapsed in 2,4) {
    Update-TaskStore -Now $clock.AddSeconds($elapsed)
    Assert-Poll (-not $state.StoreProcess) 'An unchanged idle store restarted the helper'
  }

  [IO.File]::WriteAllText($stateWal,'first WAL update')
  Update-TaskStore -Now $clock.AddSeconds(6)
  Assert-Poll $state.StoreProcess 'A state WAL change did not start a read'
  [IO.File]::WriteAllText($historyWal,'second WAL update')
  Complete-StorePoll $clock.AddSeconds(6)
  Update-TaskStore -Now $clock.AddSeconds(8)
  Complete-StorePoll $clock.AddSeconds(8)

  [IO.File]::Delete($stateWal)
  Update-TaskStore -Now $clock.AddSeconds(10)
  Complete-StorePoll $clock.AddSeconds(10)

  # A same-size WAL rewrite is still a change when its write time updates.
  [IO.File]::SetLastWriteTimeUtc($historyWal,[IO.File]::GetLastWriteTimeUtc($historyWal).AddSeconds(5))
  Update-TaskStore -Now $clock.AddSeconds(12)
  Complete-StorePoll $clock.AddSeconds(12)

  # A replacement can retain its prior write time and length.
  [IO.File]::SetCreationTimeUtc($stateDB,[IO.File]::GetCreationTimeUtc($stateDB).AddDays(-1))
  Update-TaskStore -Now $clock.AddSeconds(14)
  Complete-StorePoll $clock.AddSeconds(14)

  $rollout=New-TaskRolloutState -File (Get-Item -LiteralPath $stateDB)
  Read-TaskEvent -FileState $rollout -Line '{"type":"event_msg","timestamp":"2026-12-01T12:00:00Z","payload":{"type":"task_started","turn_id":"new-turn"}}' -Historical $false
  Update-TaskStore -Now $clock.AddSeconds(16)
  Complete-StorePoll $clock.AddSeconds(16)

  Update-TaskStore -Now $clock.AddSeconds(34)
  Assert-Poll (-not $state.StoreProcess) 'The idle check ran before its reconciliation interval'
  [IO.File]::WriteAllText($answer,'{"available":false,"threads":[]}')
  Update-TaskStore -Now $clock.AddSeconds(36)
  Complete-StorePoll $clock.AddSeconds(36)
  Assert-Poll (-not $state.StoreAvailable) 'A failed read was left marked as available'

  [IO.File]::WriteAllText($answer,'{"available":true,"threads":[]}')
  Update-TaskStore -Now $clock.AddSeconds(38)
  Complete-StorePoll $clock.AddSeconds(38)
  Assert-Poll $state.StoreAvailable 'A failed read was not retried on the next check'
  'PASS: task store polling, WAL changes, rollover reconciliation, and failure retry'
} finally {
  if ($state -and $state.StoreProcess) {
    if (-not $state.StoreProcess.HasExited) { $state.StoreProcess.Kill() }
    $state.StoreProcess.Dispose()
  }
  foreach ($path in $fileList) { [IO.File]::Delete($path) }
  [IO.Directory]::Delete($fixture)
}
