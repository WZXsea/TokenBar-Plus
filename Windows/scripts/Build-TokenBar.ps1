#requires -Version 5.1
[CmdletBinding()]
param([switch]$SkipTests, [switch]$NoInstaller)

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
        & cargo build --manifest-path ../Helper/Cargo.toml --release --locked
        if ($LASTEXITCODE -ne 0) { throw 'tokenbar-helper build failed.' }
        $hostLine = & rustc -vV | Select-String '^host: '
        $targetTriple = $hostLine.ToString().Substring(6).Trim()
        if ($targetTriple -ne 'x86_64-pc-windows-msvc') {
            throw 'This Windows package currently requires x86_64-pc-windows-msvc.'
        }
        $binaryDirectory = Join-Path $projectRoot 'src-tauri/binaries'
        New-Item -ItemType Directory -Force -Path $binaryDirectory | Out-Null
        $sourceHelper = Join-Path $repositoryRoot 'Helper/target/release/tokenbar-helper.exe'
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
        if ($NoInstaller) { & npm.cmd run tauri -- build --no-bundle }
        else { & npm.cmd run package }
        if ($LASTEXITCODE -ne 0) { throw 'Windows packaging failed.' }
        Write-Output ('Application: ' + (Join-Path $projectRoot 'src-tauri/target/release/tokenbar-windows.exe'))
        Write-Output ('Build log: ' + $logPath)
    } finally { Pop-Location }
} finally { Stop-Transcript | Out-Null }
