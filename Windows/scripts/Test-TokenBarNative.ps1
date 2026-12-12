#requires -Version 7.0
[CmdletBinding()]
param([string]$EvidenceDirectory)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP) {
    throw 'The isolated native verification entry point requires a Windows GitHub Actions runner.'
}
$project = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$identifier = 'com.wuruoye.tokenbar.native.test.' + [Guid]::NewGuid().ToString('N')
$runDirectory = Join-Path $env:RUNNER_TEMP $identifier
if (-not $EvidenceDirectory) { $EvidenceDirectory = Join-Path $env:RUNNER_TEMP 'tokenbar-native-evidence' }
$EvidenceDirectory = [IO.Path]::GetFullPath($EvidenceDirectory)
New-Item -ItemType Directory -Path $runDirectory | Out-Null
New-Item -ItemType Directory -Force -Path $EvidenceDirectory | Out-Null

$knownLocal = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
$configPath = Join-Path $runDirectory 'tauri.native.json'
$configuration = @{
    identifier = $identifier
    productName = 'TokenBar Native Verification'
    build = @{ beforeBuildCommand = $null; devUrl = $null }
}
$configuration | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $configPath -Encoding utf8NoBOM
$manifest = Join-Path $project 'src-tauri/Cargo.toml'
$startedRunner = $null

try {
    Push-Location $project
    try {
        if (-not (Test-Path -LiteralPath 'dist/index.html' -PathType Leaf)) {
            throw 'The frontend bundle is missing. Run Build-TokenBar.ps1 first.'
        }
        $helper = Join-Path $project 'src-tauri/binaries/tokenbar-helper-x86_64-pc-windows-msvc.exe'
        if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
            throw 'The native Helper sidecar is missing. Run Build-TokenBar.ps1 first.'
        }
        & npm.cmd run tauri -- build --debug --no-bundle --features ui-test --config $configPath -- --locked
        if ($LASTEXITCODE -ne 0) { throw 'Native verification build failed.' }
        $cargoMetadata = & cargo metadata --manifest-path $manifest --no-deps --locked --format-version 1
        if ($LASTEXITCODE -ne 0) { throw 'Could not locate the native verification binary.' }
        $target = ($cargoMetadata | ConvertFrom-Json).target_directory
        $source = Join-Path $target 'debug/tokenbar-windows.exe'
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw 'The Tauri debug binary was not produced.'
        }
        $testBinary = Join-Path $runDirectory 'tokenbar-native-test.exe'
        Copy-Item -LiteralPath $source -Destination $testBinary
        Remove-Item -LiteralPath $source
        Copy-Item -LiteralPath $helper -Destination (Join-Path $runDirectory 'tokenbar-helper.exe')
        & rustc --edition=2021 tests/codex-quota-fixture.rs -o (Join-Path $runDirectory 'test-quota.exe')
        if ($LASTEXITCODE -ne 0) { throw 'Synthetic quota provider could not be built.' }

        $env:TOKENBAR_NATIVE_EXE = $testBinary
        $env:TOKENBAR_NATIVE_IDENTIFIER = $identifier
        $env:TOKENBAR_NATIVE_RUN_DIR = $runDirectory
        $env:TOKENBAR_NATIVE_KNOWN_LOCAL = $knownLocal
        $env:TOKENBAR_NATIVE_EVIDENCE = $EvidenceDirectory
        $stdout = Join-Path $EvidenceDirectory 'native-test.stdout.log'
        $stderr = Join-Path $EvidenceDirectory 'native-test.stderr.log'
        $runnerArgs = @{
            FilePath = (Get-Command node).Source
            ArgumentList = 'tests/lifecycle.native.mjs'
            WorkingDirectory = $project
            PassThru = $true
            RedirectStandardOutput = $stdout
            RedirectStandardError = $stderr
        }
        $startedRunner = Start-Process @runnerArgs
        if (-not $startedRunner.WaitForExit(240000)) {
            throw 'Native verification exceeded its four-minute runtime limit.'
        }
        Get-Content -LiteralPath $stdout
        if ((Get-Item -LiteralPath $stderr).Length) { Get-Content -LiteralPath $stderr }
        if ($startedRunner.ExitCode -ne 0) { throw 'Windows native verification failed; see the evidence directory.' }
    } finally { Pop-Location }
} catch {
    if (-not (Test-Path -LiteralPath (Join-Path $EvidenceDirectory 'native-report.json'))) {
        @{ outcome = 'failed'; error = $_.Exception.Message } | ConvertTo-Json |
            Set-Content -LiteralPath (Join-Path $EvidenceDirectory 'native-report.json') -Encoding utf8NoBOM
    }
    throw
} finally {
    if ($startedRunner -and -not $startedRunner.HasExited) {
        & taskkill.exe /PID $startedRunner.Id /T /F | Out-Null
    }
    foreach ($name in 'EXE', 'IDENTIFIER', 'RUN_DIR', 'KNOWN_LOCAL', 'EVIDENCE') {
        Remove-Item ("env:TOKENBAR_NATIVE_" + $name) -ErrorAction SilentlyContinue
    }
    if ($knownLocal) {
        $testData = Join-Path $knownLocal $identifier
        if (Test-Path -LiteralPath $testData) { Remove-Item -LiteralPath $testData -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $runDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
