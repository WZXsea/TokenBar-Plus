#requires -Version 7.0
[CmdletBinding()]
param([Parameter(Mandatory)][string]$InstallDirectory)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Installed app verification requires a disposable GitHub-hosted Windows runner.'
}
$expected = Join-Path $env:RUNNER_TEMP 'TokenBarInstalled'
if ([IO.Path]::GetFullPath($InstallDirectory) -ne $expected) { throw 'Unexpected installation directory.' }
$exe = Join-Path $expected 'tokenbar-windows.exe'
$built = Join-Path $PSScriptRoot '../src-tauri/target/release/tokenbar-windows.exe'
# Tauri CLI 2.11.4 patches the first bundle-type marker for NSIS, then restores
# the source EXE. Reproduce exactly that change in memory before comparing hashes.
# https://github.com/tauri-apps/tauri/blob/tauri-cli-v2.11.4/crates/tauri-bundler/src/bundle.rs#L86-L92
$expectedBytes = [IO.File]::ReadAllBytes($built)
$marker = '__TAURI_BUNDLE_TYPE_VAR_UNK'
$offset = [Text.Encoding]::ASCII.GetString($expectedBytes).IndexOf($marker, [StringComparison]::Ordinal)
if ($offset -lt 0) { throw 'Missing Tauri bundle-type marker in the release application.' }
[Text.Encoding]::ASCII.GetBytes('__TAURI_BUNDLE_TYPE_VAR_NSS').CopyTo($expectedBytes, $offset)
$expectedHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expectedBytes))
if ($expectedHash -ne (Get-FileHash -LiteralPath $exe).Hash) {
    throw 'Installed application differs beyond the Tauri NSIS marker.'
}
Write-Host "PASS Installed executable SHA-256 $expectedHash matches the NSIS build."
$expectedBytes = $null
$contents = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($exe))
if ($contents -match 'test_lifecycle_action|test_portal_sample|TOKENBAR_VERIFICATION_ID') {
    throw 'Test commands reached the public executable.'
}
$contents = $null
$version = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
Write-Host "Installed executable product version $version"

# This runner is disposable. Leave Windows known folders intact and give
# the installed program only synthetic, empty data sources.
$root = Join-Path $env:RUNNER_TEMP ('TokenBarInstallerProbe-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $root -ItemType Directory | Out-Null
$data = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'com.wuruoye.tokenbar.windows'
if (Test-Path -LiteralPath $data) { throw 'Expected a runner without any previous TokenBar data.' }
New-Item -Path $data -ItemType Directory | Out-Null
$settings = Join-Path $data 'settings.json'
@{
    refreshSeconds = 300; recentLimit = 17; taskbarEnabled = $false; syncEnabled = $false
    checkForUpdates = $false; memoryEnabled = $false; showClaude = $false; showGrok = $false
    showAntigravity = $false; showWorkbuddy = $false; showZcode = $false
} | ConvertTo-Json | Set-Content -LiteralPath $settings -Encoding utf8NoBOM
$before = (Get-FileHash -LiteralPath $settings).Hash
$log = Join-Path $data 'logs/runtime.log'
$start = [Diagnostics.ProcessStartInfo]::new($exe)
$start.UseShellExecute = $false
$start.WorkingDirectory = $expected
$start.ArgumentList.Add('--background')
foreach ($key in 'CODEX_HOME','CLAUDE_CONFIG_DIR','GROK_HOME','ANTIGRAVITY_HOME','ZCODE_DATA_BASE_DIR','WORKBUDDY_CONFIG_DIR','WEBVIEW2_USER_DATA_FOLDER') {
    $start.Environment[$key] = Join-Path $root $key
    New-Item -Path $start.Environment[$key] -ItemType Directory | Out-Null
}
$start.Environment['HTTPS_PROXY'] = 'http://127.0.0.1:9'
$start.Environment['HTTP_PROXY'] = 'http://127.0.0.1:9'
$start.Environment['CODEX_CLI_PATH'] = Join-Path $expected 'tokenbar-helper.exe'
$process = [Diagnostics.Process]::Start($start)
try {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $ready = $false
    while ($timer.Elapsed.TotalSeconds -lt 50) {
        if ($process.HasExited) { throw "Release application exited with code $($process.ExitCode)." }
        if (Test-Path -LiteralPath $log) {
            $entries = @(Get-Content -LiteralPath $log | Where-Object { $_.EndsWith('}') } | ConvertFrom-Json | Where-Object { $_.pid -eq $process.Id })
            $events = @($entries | ForEach-Object { $_.event })
            if ($events -contains 'panic') { throw 'Installed application recorded a panic.' }
            $success = @($entries | Where-Object { $_.event -eq 'refresh-finished' -and $_.fields.success })
            if ($events -contains 'primary-ready' -and $success.Count -gt 0) {
                $ready = $true
                Write-Host "PASS Installed tray startup and first Helper refresh in $($timer.ElapsedMilliseconds) ms."
                break
            }
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $ready) { throw 'Installed tray application did not publish its first snapshot.' }
    if ((Get-FileHash -LiteralPath $settings).Hash -ne $before) { throw 'Startup rewrote existing preferences.' }
} finally {
    if (-not $process.HasExited) {
        $process.Kill($true)
        $process.WaitForExit()
    }
    $process.Dispose()
}
