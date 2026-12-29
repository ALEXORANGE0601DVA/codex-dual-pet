# One sorted snapshot for both readers. Return an actual FileInfo[] even for
# zero or one file, so an empty directory cannot trigger a second discovery.
function Get-RolloutSnapshot {
  param([string]$Directory)
  $options = [IO.EnumerationOptions]::new()
  $options.RecurseSubdirectories = $true
  $options.AttributesToSkip = 'Hidden, System, ReparsePoint'
  # Never publish a partial tree as a mass deletion during an access failure.
  $options.IgnoreInaccessible = $false
  $files = [IO.DirectoryInfo]::new($Directory).GetFiles('*.jsonl', $options)
  if ($files.Length -gt 1) {
    # Bind FileInfo getters directly to avoid a PowerShell callback per file.
    # Ties must remain stable when the filesystem changes enumeration order.
    $byTime = [IO.FileInfo].GetProperty('LastWriteTimeUtc').GetMethod.CreateDelegate([Func[IO.FileInfo,datetime]])
    $byPath = [IO.FileInfo].GetProperty('FullName').GetMethod.CreateDelegate([Func[IO.FileInfo,string]])
    $newest = [Linq.Enumerable]::OrderByDescending($files, $byTime)
    $ordered = [Linq.Enumerable]::ThenBy($newest, $byPath, [StringComparer]::OrdinalIgnoreCase)
    $files = [Linq.Enumerable]::ToArray($ordered)
  }
  return ,$files
}
