$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\pet\task-activity.ps1')

function Assert-Store($OK,[string]$Reason) {
  if (-not $OK) { throw $Reason }
}
if (-not $IsWindows -or -not [Environment]::Is64BitProcess -or
    -not [IO.File]::Exists((Join-Path ([Environment]::SystemDirectory) 'winsqlite3.dll'))) {
  'SKIP: Windows system SQLite unavailable, see task-store-poll.test.ps1 for fallback coverage.'
  return
}

# Keep two disposable databases open for real WAL and exclusive lock tests.
$writerSource=@'
const { DatabaseSync } = require("node:sqlite");
const { join } = require("node:path");
const root = process.argv[1];
const db = new DatabaseSync(join(root, "state_5.sqlite"));
const history = new DatabaseSync(join(root, "thread_history_1.sqlite"));
db.exec("CREATE TABLE threads(id TEXT, rollout_path TEXT, source TEXT, thread_source TEXT, archived INTEGER)");
const thread = db.prepare("INSERT INTO threads VALUES(?, 'unused', ?, ?, ?)");
thread.run("main", "vscode", "appServer", 0);
thread.run("child", JSON.stringify({subagent:{thread_spawn:{parent_thread_id:"main"}}}), "agent", 0);
thread.run("old", "cli", "cli", 1);
history.exec("CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, root_turn_id TEXT, status TEXT, started_at INTEGER, completed_at INTEGER, rollout_ordinal INTEGER)");
history.exec("INSERT INTO thread_turns VALUES ('main','stale',NULL,'completed',42,43,1), ('main','new',NULL,'inProgress',42,NULL,2), ('child','sub',NULL,'inProgress',44,NULL,1), ('old','ignored',NULL,'inProgress',3,NULL,1)");
console.log("ready");
const input = require("node:readline").createInterface({ input: process.stdin });
input.on("line", line => {
  if (line === "lock") history.exec("BEGIN EXCLUSIVE");
  if (line === "unlock") history.exec("ROLLBACK");
  if (line === "wal") history.exec("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; UPDATE thread_turns SET status='completed' WHERE turn_id='new'");
  console.log("ok");
});
input.on("close", () => { db.close(); history.close(); });
'@

function Sync-Writer([string]$Action) {
  if ($Action) { $writer.StandardInput.WriteLine($Action) }
  $read=$writer.StandardOutput.ReadLineAsync()
  Assert-Store ($read.Wait(5000) -and $read.Result -in 'ok','ready') 'SQLite fixture did not respond'
}
function Start-StoreRead([int]$Seconds) {
  Update-TaskStore -Now $clock.AddSeconds($Seconds)
  Assert-Store ($state.NativeRead -and -not $state.StoreProcess) 'Expected an in-process read without a Node helper'
  Assert-Store ($state.NativeRead.Wait(4000)) 'Native query timed out'
}
function Finish-StoreRead([int]$Seconds) {
  Update-TaskStore -Now $clock.AddSeconds($Seconds).AddMilliseconds(250)
  Assert-Store (-not $state.NativeRead -and -not $state.StoreProcess) 'Read was not collected cleanly'
}

$fixture=Join-Path ([IO.Path]::GetTempPath()) ('pet store 中文 '+[guid]::NewGuid().ToString('n'))
[void][IO.Directory]::CreateDirectory($fixture)
$writer=$null
try {
  Initialize-TaskActivity -CodexDirectory $fixture
  $state=$script:TaskActivity
  $clock=[datetime]::UtcNow
  Update-TaskStore -Now $clock
  Assert-Store (-not $state.NativeRead -and -not $state.StoreProcess -and -not $state.StoreAvailable) 'Missing databases started a worker'
  Assert-Store (-not [IO.File]::Exists($state.StoreFiles[0])) 'Poll created an absent database'

  $start=[Diagnostics.ProcessStartInfo]::new()
  $start.FileName=$state.NodePath
  foreach ($arg in '--no-warnings','-e',$writerSource,$fixture) { $start.ArgumentList.Add($arg) }
  $start.UseShellExecute=$false
  $start.CreateNoWindow=$true
  $start.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
  $start.RedirectStandardInput=$true
  $start.RedirectStandardOutput=$true
  $writer=[Diagnostics.Process]::Start($start)
  Sync-Writer
  Start-StoreRead 2
  Finish-StoreRead 2
  Assert-Store ($state.StoreAvailable -and $state.StoreRows.Count -eq 3) 'Invalid native snapshot'
  Assert-Store ($state.StoreRows.main.turn_id -eq 'new' -and $state.StoreRows.main.status -eq 'inProgress') 'Latest turn tie-break is wrong'
  Assert-Store ($state.StoreRows.child.is_subagent -and $state.StoreRows.child.parent_thread_id -eq 'main' -and $state.StoreRows.old.archived) 'Missing metadata'
  Update-TaskStore -Now $clock.AddSeconds(4)
  Assert-Store (-not $state.NativeRead -and -not $state.StoreProcess) 'Unchanged snapshot was re-read'

  Sync-Writer 'lock'
  $state.StoreNeedsRefresh=$true
  Start-StoreRead 6
  Finish-StoreRead 6
  Assert-Store (-not $state.StoreAvailable -and $state.NativeStorePath) 'A writer lock disabled the native path or published an invalid result'
  Sync-Writer 'unlock'
  Start-StoreRead 8
  Sync-Writer 'wal'
  Finish-StoreRead 8
  Assert-Store ($state.StoreRows.main.status -eq 'inProgress') 'Early snapshot contained the later commit'
  Start-StoreRead 10
  Finish-StoreRead 10
  Assert-Store ($state.StoreAvailable -and $state.StoreRows.main.status -eq 'completed') 'WAL-only change during a read was missed'

  foreach ($at in 12,14,16,18,20,22,24,26,28,30) {
    $state.StoreNeedsRefresh=$true
    Start-StoreRead $at
    Finish-StoreRead $at
  }
  Update-TaskStore -Now $clock.AddSeconds(48)
  Assert-Store (-not $state.NativeRead -and -not $state.StoreProcess) 'Idle reconciliation ran early'
  Start-StoreRead 50
  Finish-StoreRead 50
  $nativeRows=$state.StoreRows

  # Simulate an unavailable DLL entry point, then exercise the original helper.
  $state.NativeRead=[Threading.Tasks.Task]::FromException([EntryPointNotFoundException]::new())
  Update-TaskStore -Now $clock.AddSeconds(52)
  Assert-Store (-not $state.NativeStorePath -and $state.StoreProcess) 'Node fallback was not selected'
  Assert-Store ($state.StoreProcess.WaitForExit(5000)) 'Fallback failed to finish'
  [void]$state.StoreOutput.GetAwaiter().GetResult()
  Update-TaskStore -Now $clock.AddSeconds(52).AddMilliseconds(250)
  Assert-Store ($state.StoreAvailable -and $state.StoreRows.Count -eq $nativeRows.Count) 'Fallback snapshot missing'
  foreach ($id in $nativeRows.Keys) {
    foreach ($field in 'thread_id','turn_id','started_at','status','is_subagent','parent_thread_id','archived') {
      Assert-Store ([string]$nativeRows[$id].$field -ceq [string]$state.StoreRows[$id].$field) "Reader mismatch in $field"
    }
  }
  'PASS: read-only Windows SQLite, lock retry, WAL changes, 10 forced reads without helpers, reconciliation and Node parity'
} finally {
  if ($writer) {
    $writer.StandardInput.Close()
    if (-not $writer.WaitForExit(4000)) { $writer.Kill(); $writer.WaitForExit() }
    $writer.Dispose()
  }
  if ($state.StoreProcess) {
    if (-not $state.StoreProcess.HasExited) { $state.StoreProcess.Kill() }
    $state.StoreProcess.Dispose()
  }
  if ($state.NativeRead) { try { [void]$state.NativeRead.Wait(4000) } catch { } }
  foreach ($base in 'state_5.sqlite','thread_history_1.sqlite') {
    foreach ($suffix in '','-shm','-wal','-journal') { [IO.File]::Delete((Join-Path $fixture ($base+$suffix))) }
  }
  [IO.Directory]::Delete($fixture)
}
