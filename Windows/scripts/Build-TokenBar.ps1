#requires -Version 5.1
[CmdletBinding()]
param([switch]$SkipTests, [switch]$NoInstaller, [switch]$PrepareNativeTests)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $projectRoot '..'))
$logDirectory = Join-Path $repositoryRoot '.logs'
New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null
$logPath = Join-Path $logDirectory ('windows-build-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
Start-Transcript -Path $logPath | Out-Null
try {
    $packageLock = Get-Content -LiteralPath (Join-Path $repositoryRoot 'Package.resolved') -Raw | ConvertFrom-Json
    $box2dPin = @($packageLock.pins | Where-Object { $_.identity -eq 'box2d' })
    if ($box2dPin.Count -ne 1 -or $box2dPin[0].state.version -ne '3.2.0' -or
        $box2dPin[0].location -ne 'https://github.com/erincatto/box2d.git' -or
        $box2dPin[0].state.revision -notmatch '^[0-9a-f]{40}$') {
        throw 'Package.resolved must pin the official Box2D 3.2.0 source.'
    }
    $box2dRevision = $box2dPin[0].state.revision
    $box2dDirectory = Join-Path $repositoryRoot ".build/windows/box2d/$box2dRevision"
    New-Item -ItemType Directory -Force -Path $box2dDirectory | Out-Null
    if (-not (Test-Path -LiteralPath (Join-Path $box2dDirectory '.git'))) {
        & git -C $box2dDirectory init --quiet
        if ($LASTEXITCODE -ne 0) { throw 'Box2D checkout initialization failed.' }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $box2dDirectory 'LICENSE') -PathType Leaf)) {
        & git -C $box2dDirectory fetch --quiet --depth=1 'https://github.com/erincatto/box2d.git' $box2dRevision
        if ($LASTEXITCODE -ne 0) { throw 'Fetching the pinned Box2D revision failed.' }
        & git -C $box2dDirectory checkout --quiet --detach $box2dRevision
        if ($LASTEXITCODE -ne 0) { throw 'Checking out the pinned Box2D revision failed.' }
    }
    $box2dHead = & git -C $box2dDirectory rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $box2dHead -cne $box2dRevision) { throw 'Box2D checkout revision does not match Package.resolved.' }
    $box2dChanges = & git -C $box2dDirectory status --porcelain --untracked-files=all -- src include LICENSE
    if ($LASTEXITCODE -ne 0 -or $box2dChanges) { throw 'The pinned Box2D source checkout has local changes.' }

    Push-Location $projectRoot
    try {
        $profile = 'release'
        if ($PrepareNativeTests) {
            $profile = 'debug'
            & cargo build --manifest-path ../Helper/Cargo.toml --locked --bin tokenbar-helper
        } else {
            & cargo build --manifest-path ../Helper/Cargo.toml --release --locked --bin tokenbar-helper
        }
        if ($LASTEXITCODE -ne 0) { throw 'tokenbar-helper build failed.' }
        $hostLine = & rustc -vV | Select-String '^host: '
        $targetTriple = $hostLine.ToString().Substring(6).Trim()
        if ($targetTriple -ne 'x86_64-pc-windows-msvc') {
            throw 'This Windows package currently requires x86_64-pc-windows-msvc.'
        }
        $binaryDirectory = Join-Path $projectRoot 'src-tauri/binaries'
        New-Item -ItemType Directory -Force -Path $binaryDirectory | Out-Null
        $helperMetadata = & cargo metadata --manifest-path ../Helper/Cargo.toml --locked --no-deps --format-version 1
        if ($LASTEXITCODE -ne 0) { throw 'Could not locate the helper build directory.' }
        $sourceHelper = Join-Path ($helperMetadata | ConvertFrom-Json).target_directory "$profile/tokenbar-helper.exe"
        $appMetadata = & cargo metadata --manifest-path src-tauri/Cargo.toml --locked --no-deps --format-version 1
        if ($LASTEXITCODE -ne 0) { throw 'Could not locate the Windows build directory.' }
        $appMetadata = $appMetadata | ConvertFrom-Json
        $backendVersion = ($appMetadata.packages | Where-Object { $_.name -eq 'tokenbar-windows' }).version
        $tauriVersion = (Get-Content -LiteralPath 'src-tauri/tauri.conf.json' -Raw | ConvertFrom-Json).version
        $frontendVersion = (Get-Content -LiteralPath 'package.json' -Raw | ConvertFrom-Json).version
        if ($backendVersion -cne $frontendVersion -or $backendVersion -cne $tauriVersion) {
            throw 'Windows versions disagree in Cargo.toml, package.json and tauri.conf.json.'
        }
        $bundledHelper = Join-Path $binaryDirectory "tokenbar-helper-$targetTriple.exe"
        Copy-Item -LiteralPath $sourceHelper -Destination $bundledHelper -Force
        & npm.cmd ci --no-fund --no-audit
        if ($LASTEXITCODE -ne 0) { throw 'npm ci failed.' }
        & npm.cmd run build
        if ($LASTEXITCODE -ne 0) { throw 'Frontend build failed.' }
        if (-not $SkipTests) {
            & npm.cmd test
            if ($LASTEXITCODE -ne 0) { throw 'Frontend tests failed.' }
            & cargo test --manifest-path src-tauri/Cargo.toml --locked
            if ($LASTEXITCODE -ne 0) { throw 'Windows backend tests failed.' }
        }
        & node scripts/licenses.mjs
        if ($LASTEXITCODE -ne 0) { throw 'Dependency license generation failed.' }
        if ($PrepareNativeTests) { return }
        if ($NoInstaller) { & npm.cmd run tauri -- build --no-bundle -- --locked }
        else { & npm.cmd run package }
        if ($LASTEXITCODE -ne 0) { throw 'Windows packaging failed.' }
        Write-Output ('Application: ' + (Join-Path $appMetadata.target_directory 'release/tokenbar-windows.exe'))
        Write-Output ('Build log: ' + $logPath)
    } finally { Pop-Location }
} finally { Stop-Transcript | Out-Null }
