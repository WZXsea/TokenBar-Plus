#requires -Version 5.1
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Push-Location $projectRoot
try {
    $metadata = & cargo metadata --manifest-path src-tauri/Cargo.toml --locked --no-deps --format-version 1
    if ($LASTEXITCODE -ne 0) { throw 'Could not locate the Windows build directory.' }
    $application = Join-Path ($metadata | ConvertFrom-Json).target_directory 'release/tokenbar-windows.exe'
} finally { Pop-Location }
if (-not (Test-Path -LiteralPath $application -PathType Leaf)) {
    throw 'Build TokenBar first with Windows/scripts/Build-TokenBar.ps1.'
}
# Let the single-instance handler activate a running copy without interrupting a scan.
Start-Process -FilePath $application -WorkingDirectory (Split-Path -Parent $application) -WindowStyle Hidden
