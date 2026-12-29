param()
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. (Join-Path $repo 'pet/task-wait-source.ps1')
Add-Type -Path (Join-Path $repo 'pet/TaskWaitStatus.cs')

# Use a private fixture socket. Exchange real WebSocket frames using only
# synthetic thread metadata, including one server request that must be ignored.
$sockPath=Join-Path ([IO.Path]::GetTempPath()) ('pet-'+[guid]::NewGuid().ToString('N')+'.sock')
$listener=[Net.Sockets.Socket]::new('Unix','Stream','Unspecified')
try {
  $listener.Bind([Net.Sockets.UnixDomainSocketEndPoint]::new($sockPath))
  $listener.Listen(1)
  $state=@{WaitSocket=$sockPath;WaitingThreads=@();LastWaitSnapshotAt=[datetime]::MinValue}
  Update-TaskWaitStatus $state
  if (-not $state.WaitRead) { throw 'A local socket did not start the status read' }
  $client=$listener.Accept()
  $stream=[Net.Sockets.NetworkStream]::new($client,$true)
  $stream.ReadTimeout=2000
  $r=[IO.StreamReader]::new($stream,[Text.Encoding]::ASCII,$false,1024,$true)
  while ($line=$r.ReadLine()) {
    if ($line -match '^Sec-WebSocket-Key:\s*(.+)$') { $key=$Matches[1].Trim() }
  }
  $digest=[Security.Cryptography.SHA1]::HashData([Text.Encoding]::ASCII.GetBytes($key+'258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
  $header="HTTP/1.1 101 Switching Protocols`r`nUpgrade: websocket`r`nConnection: Upgrade`r`nSec-WebSocket-Accept: "+[Convert]::ToBase64String($digest)+"`r`n`r`n"
  $bytes=[Text.Encoding]::ASCII.GetBytes($header)
  $stream.Write($bytes,0,$bytes.Length)
  $options=[Net.WebSockets.WebSocketCreationOptions]::new()
  $options.IsServer=$true
  $ws=[Net.WebSockets.WebSocket]::CreateFromStream($stream,$options)
  $deadline=[Threading.CancellationTokenSource]::new(4000)
  function Write-Frame($Object) {
    $bytes=[Text.Encoding]::UTF8.GetBytes(($Object | ConvertTo-Json -Depth 12 -Compress))
    $ws.SendAsync([ArraySegment[byte]]::new($bytes),'Text',$true,$deadline.Token).GetAwaiter().GetResult() | Out-Null
  }
  function Read-Frame {
    $bytes=[byte[]]::new(8192)
    $frame=$ws.ReceiveAsync([ArraySegment[byte]]::new($bytes),$deadline.Token).GetAwaiter().GetResult()
    return [Text.Encoding]::UTF8.GetString($bytes,0,$frame.Count) | ConvertFrom-Json
  }
  $request=Read-Frame
  if ($request.method -ne 'initialize') { throw 'Missing handshake' }
  Write-Frame @{id=$request.id;result=@{}}
  if ((Read-Frame).method -ne 'initialized') { throw 'Missing initialized notification' }
  $request=Read-Frame
  if ($request.method -ne 'thread/loaded/list') { throw 'Expected loaded thread list' }
  Write-Frame @{id=$request.id;method='item/commandExecution/requestApproval';params=@{}}
  Write-Frame @{id=$request.id;result=@{data=@('approved','prompt','ordinary');nextCursor=$null}}
  foreach ($id in 'approved','prompt','ordinary') {
    $read=Read-Frame
    if ($read.method -ne 'thread/read' -or $read.params.threadId -ne $id -or $read.params.includeTurns -ne $false) { throw 'Expected metadata-only read' }
    $flags=@{approved=@('waitingOnApproval');prompt=@('waitingOnUserInput');ordinary=@()}
    Write-Frame @{id=$read.id;result=@{thread=@{id=$id;status=@{type='active';activeFlags=$flags[$id]}}}}
  }
  $result=$state.WaitRead.GetAwaiter().GetResult()
  if (($result -join ',') -ne 'approved,prompt') { throw 'Wrong waiting thread IDs' }
  'PASS: approval and user-input flags over a local WebSocket'
} finally {
  if ($ws) { $ws.Dispose() }
  if ($r) { $r.Dispose() }
  if ($stream) { $stream.Dispose() }
  if ($deadline) { $deadline.Dispose() }
  $listener.Dispose()
  if ([IO.File]::Exists($sockPath)) { [IO.File]::Delete($sockPath) }
}
