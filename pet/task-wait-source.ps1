# The default desktop may only expose rollout events. A shared app server also
# exposes pending approvals, read in the background without joining any chat.
function Update-TaskWaitStatus {
  param([hashtable]$State)
  if ($State.WaitUnsupported) { return }
  if ($State.WaitRead) {
    if (-not $State.WaitRead.IsCompleted) { return }
    try { $State.WaitingThreads=@($State.WaitRead.GetAwaiter().GetResult()) } catch { $State.WaitingThreads=@() }
    $State.LastWaitSnapshotAt=[datetime]::UtcNow
    $State.WaitRead=$null
  }
  if (-not (Test-Path -LiteralPath $State.WaitSocket -PathType Leaf)) { $State.WaitingThreads=@(); return }
  if (-not ('PetTaskWaitStatus' -as [type])) {
    try { Add-Type -Path (Join-Path $PSScriptRoot 'TaskWaitStatus.cs') -ErrorAction Stop }
    catch { $State.WaitUnsupported=$true; return }
  }
  $State.WaitRead=[PetTaskWaitStatus]::ReadAsync($State.WaitSocket)
}

# Return only call IDs and lifecycle metadata. Never retain prompts or answers.
function Get-TaskWaitUpdates {
  param($Record)
  if ($Record.type -cne 'response_item') { return }
  $item = $Record.payload
  if ($item.type -ceq 'function_call') {
    if (-not $item.call_id -or $item.name -cnotin @('request_user_input','request_user_input_async')) { return }
    try { $arguments = $item.arguments | ConvertFrom-Json -ErrorAction Stop } catch { return }
    if ($arguments.questions -isnot [array] -or $arguments.questions.Count -lt 1) { return }
    if ($item.name -ceq 'request_user_input') {
      return [pscustomobject]@{ Action='openSync'; CallId=$item.call_id }
    }
    return [pscustomobject]@{ Action='queueAsync'; CallId=$item.call_id; QuestionCount=$arguments.questions.Count }
  }
  if ($item.type -ceq 'function_call_output' -and $item.call_id) {
    # A delivery receipt leaves an asynchronous question open until the user replies.
    # The caller checks the ID before using this result. Only parse receipt-shaped data.
    $accepted = $false
    if ($item.output -is [string] -and $item.output -cmatch '^\s*\{\s*"accepted"\s*:') {
      try {
        $receipt = $item.output | ConvertFrom-Json -ErrorAction Stop
        $accepted = $receipt.accepted -is [bool] -and $receipt.accepted
      } catch { }
    }
    return [pscustomobject]@{ Action='toolResult'; CallId=$item.call_id; Accepted=$accepted }
  }
  if ($item.type -cne 'message' -or $item.role -cne 'user') { return }
  $opening = '<send_user_message_question_reply>'
  $closing = '</send_user_message_question_reply>'
  foreach ($part in $item.content) {
    if ($part.type -cne 'input_text' -or $part.text -isnot [string]) { continue }
    $text = $part.text.Trim()
    if (-not $text.StartsWith($opening,[StringComparison]::Ordinal) -or
        -not $text.EndsWith($closing,[StringComparison]::Ordinal)) { continue }
    $json = $text.Substring($opening.Length, $text.Length - $opening.Length - $closing.Length).Trim()
    if (-not $json.StartsWith('[')) { continue }
    try { $answers = $json | ConvertFrom-Json -ErrorAction Stop } catch { continue }
    foreach ($answer in $answers) {
      if ($answer.questionItemId -isnot [string]) { continue }
      try { $id = $answer.questionItemId | ConvertFrom-Json -ErrorAction Stop } catch { continue }
      if ($id -isnot [array] -or $id.Length -ne 3 -or $id[0] -cne 'request_user_input_async' -or
          $id[1] -isnot [string] -or -not $id[1] -or
          ($id[2] -isnot [long] -and $id[2] -isnot [int]) -or $id[2] -lt 0) { continue }
      [pscustomobject]@{ Action='resolvePart'; CallId=$id[1]; QuestionIndex=$id[2] }
    }
  }
}
