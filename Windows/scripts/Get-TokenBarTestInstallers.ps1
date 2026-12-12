#requires -Version 7.0
# Fetch in a separate workflow step so neither installer inherits the API token.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Installer comparison requires a fresh GitHub-hosted Windows runner.'
}
if ($env:BASELINE_ARTIFACT -notmatch '^[0-9]+$' -or $env:CANDIDATE_ARTIFACT -notmatch '^[0-9]+$' -or
    $env:BASELINE_ARTIFACT -eq $env:CANDIDATE_ARTIFACT) {
    throw 'Provide two different numeric Windows artifact IDs.'
}

$api = "$env:GITHUB_API_URL/repos/$env:GITHUB_REPOSITORY/actions"
$headers = @{ Authorization = "Bearer $env:GH_TOKEN"; Accept = 'application/vnd.github+json' }
$packages = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'tokenbar-packages')
$output = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'tokenbar-upgrade')

function Get-VerifiedInstaller([string]$Id, [string]$Label) {
    $artifact = Invoke-RestMethod -Uri "$api/artifacts/$Id" -Headers $headers
    $source = $artifact.workflow_run
    if ($artifact.expired -or $source.head_repository_id -ne $env:GITHUB_REPOSITORY_ID -or
        $artifact.name -cne "TokenBar-Windows-x64-$($source.head_sha)") {
        throw "Expected an unexpired $Label Windows installer from this repository."
    }
    $run = Invoke-RestMethod -Uri "$api/runs/$($source.id)" -Headers $headers
    if ($run.path -ne '.github/workflows/build.yml' -or $run.conclusion -ne 'success' -or
        $run.event -notin 'push','workflow_dispatch' -or $run.head_sha -ne $source.head_sha) {
        throw "$Label must come from a successful desktop build on this repository."
    }
    if ($Label -eq 'baseline' -and $run.head_branch -ne $env:DEFAULT_BRANCH) {
        throw 'The baseline must come from the default branch.'
    }
    if ($Label -eq 'candidate' -and $run.head_sha -ne $env:GITHUB_SHA) {
        # A verification-only change can itself need a retry against the same binary.
        & git merge-base --is-ancestor $run.head_sha $env:GITHUB_SHA
        if ($LASTEXITCODE -ne 0) { throw 'The candidate must come from this branch history.' }
        $paths = @(
            '--', '.', ':!.github/workflows/build.yml', ':!Windows/README.md',
            ':!Windows/scripts/Get-TokenBarTestInstallers.ps1', ':!Windows/scripts/Measure-TokenBar.ps1',
            ':!Windows/scripts/Test-TokenBarUpgrade.ps1'
        )
        & git diff --quiet $run.head_sha $env:GITHUB_SHA @paths
        if ($LASTEXITCODE -ne 0) { throw 'The candidate application code differs from the selected commit.' }
    }

    $zip = Join-Path $packages.FullName "$Label.zip"
    Invoke-WebRequest -Uri "$api/artifacts/$Id/zip" -Headers $headers -OutFile $zip
    $digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($artifact.digest -ne "sha256:$digest") { throw "$Label archive digest mismatch." }
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    $installer = Join-Path $packages.FullName "$Label.exe"
    try {
        $exe = @($archive.Entries | Where-Object { $_.FullName -cmatch '^TokenBar_[0-9A-Za-z.+-]+_x64-setup\.exe$' })
        $manifest = $archive.GetEntry('SHA256SUMS.txt')
        if ($archive.Entries.Count -ne 2 -or $exe.Count -ne 1 -or -not $manifest) {
            throw "Unexpected $Label archive contents."
        }
        $reader = [IO.StreamReader]::new($manifest.Open())
        try { $hash, $filename = $reader.ReadToEnd().Trim() -split '\s+', 2 } finally { $reader.Dispose() }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($exe[0], $installer)
        $sha = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($filename -cne $exe[0].FullName -or $sha -ne $hash) { throw "$Label installer digest mismatch." }
    } finally { $archive.Dispose() }
    Write-Host "Verified $Label $filename at $($run.head_sha), SHA-256 $sha"
    [ordered]@{ artifactId = $Id; runId = $source.id; commit = $run.head_sha; file = $filename; sha256 = $sha }
}

[ordered]@{
    baseline = Get-VerifiedInstaller $env:BASELINE_ARTIFACT 'baseline'
    candidate = Get-VerifiedInstaller $env:CANDIDATE_ARTIFACT 'candidate'
} | ConvertTo-Json | Set-Content -Encoding utf8NoBOM -LiteralPath (Join-Path $output.FullName 'installers.json')
