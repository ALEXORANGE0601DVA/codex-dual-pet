<#
  pet-host.ps1 — 由 Codex 插件启动的常驻 MCP 服务

  职责：
    · Codex 一开始跑，就把桌宠拉起来（已经开着就不重复开）
    · 桌宠自己带着守护逻辑：Codex 进程消失 15 秒后自动关闭
    · 顺带提供 pet 工具，可以在对话里控制它（start/stop/restart/status）
    · 意外退出时恢复一次；手动关闭、正常退出和连续故障不会循环拉起

  使用无控制台进程启动；多个 MCP 会话共享恢复状态，避免重复启动。
#>
param(
  # 桌宠本体路径。留空则自动解析：
  #   1) 本脚本同目录（部署后 pet-host.ps1 与 balance-pet.ps1 同在 %USERPROFILE%\.codex\pets\balance-pet）
  #   2) 插件目录里的这份启动链负责拉起常驻副本 %USERPROFILE%\.codex\pets\balance-pet\balance-pet.ps1
  #   3) 仓库布局：../pet/balance-pet.ps1
  [string]$PetScript
)

$ErrorActionPreference = 'Stop'

if (-not $PetScript) {
  foreach ($candidate in @(
      (Join-Path $PSScriptRoot 'balance-pet.ps1'),
      (Join-Path $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }) 'pets\balance-pet\balance-pet.ps1'),
      (Join-Path (Split-Path $PSScriptRoot -Parent) 'pet\balance-pet.ps1')
    )) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { $PetScript = $candidate; break }
  }
}

# Keep the MCP service available even when its configured pet was moved/deleted.
if (-not $PetScript) { $PetScript = Join-Path $PSScriptRoot 'balance-pet.ps1' }

# 无控制台启动器（和桌宠放在一起，插件目录里也有一份）
$launcherCandidates = @(
  (Join-Path $PSScriptRoot 'winless-launch.ps1'),
  (Join-Path (Split-Path $PetScript -Parent) 'winless-launch.ps1')
)
foreach ($launcher in $launcherCandidates) {
  if (Test-Path -LiteralPath $launcher) { . $launcher; break }
}

function Get-PetStatusPath {
  return (Join-Path ([System.IO.Path]::GetTempPath()) 'balance-pet-status.json')
}

function Get-PetProcess {
  return Get-PetSupervisorLiveProcess (Get-PetSupervisorState)
}

function Resolve-Pwsh {
  $candidates = @()
  if ($env:CODEX_MCP_NODE_PATH) {
    $candidates += (Join-Path (Split-Path $env:CODEX_MCP_NODE_PATH -Parent) 'pwsh.exe')
  }
  if ($env:USERPROFILE) {
    $candidates += (Join-Path $env:USERPROFILE '.cache\codex-runtimes\codex-primary-runtime\dependencies\native\powershell\pwsh.exe')
  }
  $candidates += (Get-Command pwsh -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
  }
  return (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
}

function Start-Pet {
  return Start-SupervisedPet
}

function Stop-Pet {
  return Stop-SupervisedPet
}

function Get-PetSummary {
  $process = Get-PetProcess
  if (-not $process) { return '桌宠当前没有运行' }
  $file = Get-PetStatusPath
  try { $status = Get-Content -LiteralPath $file -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
  catch { return ('桌宠已启动，正在准备状态：pid=' + $process.Id) }
  if ($status.pid -ne $process.Id -or -not (Get-PetStatusProcess -Status $status -PetScript $script:PetSupervisor.Script)) {
    return ('桌宠已启动，正在准备状态：pid=' + $process.Id)
  }
  return ('桌宠运行中：pid={0}，余额={1}，位置={2}，更新于 {3}' -f $status.pid, $status.balance, $status.location, $status.updated_at)
}

# Codex 一起来就把桌宠拉起来
. (Join-Path $PSScriptRoot 'pet-recovery.ps1')
Initialize-PetSupervisor -PetScript $PetScript -PowerShellPath (Resolve-Pwsh)

$petTool = @{
  name        = 'pet'
  description = '控制桌面余额桌宠：start 启动、stop 关闭、restart 重启、status 查看状态。'
  inputSchema = @{
    type       = 'object'
    properties = @{
      action = @{
        type        = 'string'
        enum        = @('start', 'stop', 'restart', 'status')
        description = '要执行的操作'
      }
    }
    required   = @('action')
  }
}

$writer = New-Object System.IO.StreamWriter([Console]::OpenStandardOutput(), (New-Object System.Text.UTF8Encoding($false)))
$writer.AutoFlush = $true
$reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), [System.Text.Encoding]::UTF8)

function Send-Message {
  param($Message)
  $writer.WriteLine(($Message | ConvertTo-Json -Depth 10 -Compress))
}

function Reply-Text {
  param($Id, [string]$Text, [bool]$IsError = $false)
  $result = @{ content = @(@{ type = 'text'; text = $Text }) }
  if ($IsError) { $result.isError = $true }
  Send-Message @{ jsonrpc = '2.0'; id = $Id; result = $result }
}

# ReadLine itself would block recovery until the next MCP request. Only the
# asynchronous I/O runs elsewhere; all PowerShell work stays on this thread.
$readTask = $reader.ReadLineAsync()
$connectionAge = [Diagnostics.Stopwatch]::StartNew()
# Desktop startup opens short-lived discovery connections before the steady
# connection. Let them answer MCP requests without launching a child or
# spending the shared crash-recovery budget.
$nextPollMs = 5000
$initialAutoStart = $true
while ($true) {
  $hasLine = $readTask.Wait(500)
  if ($hasLine) {
    $line = $readTask.GetAwaiter().GetResult()
    if ($null -eq $line) { break }
    $readTask = $reader.ReadLineAsync()
  }
  if ($connectionAge.ElapsedMilliseconds -ge $nextPollMs) {
    if ($initialAutoStart) {
      $initialAutoStart = $false
      $startResult = Start-SupervisedPet -Automatic
      [Console]::Error.WriteLine('[balance-pet] ' + $startResult)
    } else { Update-PetSupervisor }
    $nextPollMs = $connectionAge.ElapsedMilliseconds + 1000
  }
  if (-not $hasLine -or -not $line.Trim()) { continue }

  try { $message = $line | ConvertFrom-Json } catch { continue }
  if ($null -eq $message.id) { continue }
  $id = $message.id

  switch ($message.method) {
    'initialize' {
      $wanted = $message.params.protocolVersion
      $protocol = if ($wanted) { $wanted } else { '2025-06-18' }
      Send-Message @{
        jsonrpc = '2.0'
        id      = $id
        result  = @{
          protocolVersion = $protocol
          capabilities    = @{ tools = @{ listChanged = $false } }
          serverInfo      = @{ name = 'balance-pet'; version = '1.0.0' }
        }
      }
    }
    'tools/list' {
      Send-Message @{ jsonrpc = '2.0'; id = $id; result = @{ tools = @($petTool) } }
    }
    'tools/call' {
      $action = $message.params.arguments.action
      if ($action -in @('start','stop','restart')) { $initialAutoStart = $false }
      switch ($action) {
        'start'   { Reply-Text -Id $id -Text (Start-Pet) }
        'stop'    { Reply-Text -Id $id -Text (Stop-Pet) }
        'restart' { $null = Stop-Pet; Start-Sleep -Milliseconds 800; Reply-Text -Id $id -Text ('restart -> ' + (Start-Pet)) }
        'status'  { Reply-Text -Id $id -Text (Get-PetSummary) }
        default   { Reply-Text -Id $id -Text ('未知操作：' + $action) -IsError $true }
      }
    }
    'ping' {
      Send-Message @{ jsonrpc = '2.0'; id = $id; result = @{} }
    }
    default {
      Send-Message @{ jsonrpc = '2.0'; id = $id; error = @{ code = -32601; message = ('Method not found: ' + $message.method) } }
    }
  }
}

# stdin 关闭 = Codex 关掉了这个服务；桌宠由它自己的守护逻辑收尾
Write-PetSupervisorLog -Event 'host-stdin-closed'
if ($script:PetSupervisor.Watch.Process) { $script:PetSupervisor.Watch.Process.Dispose() }
$script:PetSupervisor.Mutex.Dispose()
exit 0
