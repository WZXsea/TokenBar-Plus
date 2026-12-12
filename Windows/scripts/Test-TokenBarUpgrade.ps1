#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BaselineInstaller,
    [Parameter(Mandatory)][string]$CandidateInstaller,
    [Parameter(Mandatory)][ValidateSet('15', '600')][int]$DurationSeconds,
    [Parameter(Mandatory)][string]$EvidenceDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or !$env:RUNNER_TEMP) {
    throw 'Upgrade verification requires a disposable GitHub-hosted Windows runner.'
}

$evidence = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($EvidenceDirectory)
New-Item -ItemType Directory -Path $evidence -Force | Out-Null
$reportPath = Join-Path $evidence 'upgrade-report.json'
$sandbox = Join-Path $env:RUNNER_TEMP ('TokenBarUpgrade-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $sandbox 'install'
$local = [Environment]::GetFolderPath('LocalApplicationData')
$data = Join-Path $local 'com.wuruoye.tokenbar.windows'
$settings = Join-Path $data 'settings.json'
$identity = Join-Path $data 'device.json'
$registration = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\TokenBar'
$coreFiles = 'tokenbar-windows.exe', 'tokenbar-helper.exe', 'LICENSE.txt', 'ThirdPartyLicenses.html'
$report = [ordered]@{
    schemaVersion = 1
    status = 'failed'
    durationSeconds = $DurationSeconds
    rollbackDurationSeconds = 15
    checks = [ordered]@{
        preflight = 'pending'
        baselineInstall = 'pending'
        baselineRun = 'pending'
        candidateUpgrade = 'pending'
        candidateRun = 'pending'
        candidateUninstall = 'pending'
        rollbackInstall = 'pending'
        rollbackRun = 'pending'
        rollbackUninstall = 'pending'
        cleanup = 'pending'
    }
    installations = [ordered]@{}
    startup = [ordered]@{}
    retainedSettingsAndIdentity = $false
}

function Assert-NoTokenBarProcess {
    $processes = @(Get-Process -Name 'tokenbar-windows', 'tokenbar-helper' -ErrorAction SilentlyContinue)
    if ($processes.Count -gt 0) { throw 'A TokenBar application or helper process is running.' }
}

function Invoke-Nsis([string]$Executable, [string]$CommandLine) {
    Assert-NoTokenBarProcess
    $start = [Diagnostics.ProcessStartInfo]::new($Executable)
    $start.Arguments = $CommandLine
    $start.WorkingDirectory = $sandbox
    $start.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($start)
    try {
        if (!$process.WaitForExit(180000)) { throw 'NSIS did not exit within 180 seconds.' }
        if ($process.ExitCode -ne 0) { throw "NSIS returned $($process.ExitCode)." }
    } finally {
        if (!$process.HasExited) {
            $process.Kill($true)
            $process.WaitForExit()
        }
        $process.Dispose()
    }
    Assert-NoTokenBarProcess
}

function Get-Installation([string]$ExpectedVersion) {
    $entry = Get-ItemProperty -LiteralPath $registration
    if ($entry.InstallLocation.Trim('"') -ne $install -or $entry.DisplayVersion -ne $ExpectedVersion) {
        throw 'The registered installation path or version differs from the expected package.'
    }
    $hashes = [ordered]@{}
    foreach ($file in $coreFiles) {
        $hashes[$file] = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $install $file)).Hash
    }
    return [ordered]@{ version = $entry.DisplayVersion; coreSha256 = $hashes }
}

function Assert-SettingsPreserved {
    if (!(Test-Path -LiteralPath $settings -PathType Leaf)) { throw 'The original settings file is missing.' }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $settings).Hash -ne $settingsHash) {
        throw 'The original settings file changed.'
    }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $identity).Hash -ne $identityHash) {
        throw 'The existing synthetic device identity changed.'
    }
}

function Invoke-Measurement([string]$Label, [int]$Seconds) {
    $PSNativeCommandUseErrorActionPreference = $false
    & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File (Join-Path $PSScriptRoot 'Measure-TokenBar.ps1') `
        -InstallDirectory $install -DurationSeconds $Seconds -Label $Label -EvidenceDirectory $evidence
    if ($LASTEXITCODE -ne 0) { throw "The $Label measurement exited with code $LASTEXITCODE." }
    Assert-NoTokenBarProcess
    Assert-SettingsPreserved
    $metrics = Get-Content -Raw -LiteralPath (Join-Path $evidence "$Label-metrics.json") | ConvertFrom-Json
    $report.startup[$Label] = [ordered]@{
        readyMilliseconds = $metrics.startup.readyMilliseconds
        initialRefreshMilliseconds = $metrics.startup.initialRefreshMilliseconds
    }
}

function Remove-Installation {
    # Run a copy from outside the install directory so NSIS can remove its own original.
    # _?= disables the NSIS relaunch, and must be the final, unquoted argument.
    $entry = Get-ItemProperty -LiteralPath $registration
    $uninstaller = Join-Path $install 'uninstall.exe'
    if ($entry.UninstallString.Trim('"') -ne $uninstaller) { throw 'Unexpected registered uninstall command.' }
    $copy = Join-Path $sandbox 'uninstall-copy.exe'
    Copy-Item -LiteralPath $uninstaller -Destination $copy
    Invoke-Nsis $copy "/S _?=$install"
    Remove-Item -LiteralPath $copy
    if ((Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $registration)) {
        throw 'Silent uninstall left the app directory or uninstall registration.'
    }
    Assert-SettingsPreserved
}

try {
    $step = 'preflight'
    foreach ($installer in $BaselineInstaller, $CandidateInstaller) {
        if (![IO.Path]::IsPathFullyQualified($installer) -or !($installer.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase))) {
            throw 'Installer inputs must be absolute EXE paths.'
        }
    }
    $BaselineInstaller = [IO.Path]::GetFullPath($BaselineInstaller)
    $CandidateInstaller = [IO.Path]::GetFullPath($CandidateInstaller)
    $baselineVersion = (Get-Item -LiteralPath $BaselineInstaller).VersionInfo.ProductVersion
    $candidateVersion = (Get-Item -LiteralPath $CandidateInstaller).VersionInfo.ProductVersion
    if ($baselineVersion -ne '0.1.0' -or !$candidateVersion -or $candidateVersion -eq $baselineVersion) {
        throw 'Expected the 0.1.0 baseline and a different candidate package version.'
    }
    foreach ($path in $data, (Join-Path $local 'TokenBar'), $registration,
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\TokenBar',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\TokenBar') {
        if (Test-Path -LiteralPath $path) { throw 'Expected a runner without a pre-existing TokenBar installation or data.' }
    }
    Assert-NoTokenBarProcess
    # Tauri's NSIS template can fetch a WebView2 installer when these runtime registrations are absent.
    $runtimeGuid = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $runtimeKeys = "HKLM:\Software\WOW6432Node\Microsoft\EdgeUpdate\Clients\$runtimeGuid",
        "HKCU:\Software\Microsoft\EdgeUpdate\Clients\$runtimeGuid"
    $runtimeVersion = Get-ItemPropertyValue -LiteralPath $runtimeKeys -Name 'pv' -ErrorAction SilentlyContinue
    if (!($runtimeVersion | Where-Object { $_ -and $_ -ne '0.0.0.0' })) {
        throw 'An existing WebView2 Runtime registration is required for offline installation.'
    }
    New-Item -ItemType Directory -Path $sandbox | Out-Null
    $report.checks[$step] = 'passed'

    $step = 'baselineInstall'
    # /D must be the last argument and must remain unquoted, including paths with spaces.
    Invoke-Nsis $BaselineInstaller "/S /D=$install"
    $report.installations.baseline = Get-Installation $baselineVersion
    New-Item -ItemType Directory -Path $data | Out-Null
    # 0.1.0 rejects unknown JSON properties. Newer platforms default to off in the candidate.
    [ordered]@{
        refreshSeconds = 60; recentLimit = 17; theme = 'dark'
        showClaude = $false; showGrok = $false; showAntigravity = $false
        memoryEnabled = $false; syncEnabled = $false; autostart = $false
        taskbarEnabled = $false; taskbarPlatform = 'codex'; taskbarPosition = 'left'
    } | ConvertTo-Json | Set-Content -LiteralPath $settings -Encoding utf8NoBOM
    $settingsHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $settings).Hash
    @{ id = [guid]::NewGuid().ToString(); createdAtMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() } |
        ConvertTo-Json | Set-Content -LiteralPath $identity -Encoding utf8NoBOM
    $identityHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $identity).Hash
    $report.checks[$step] = 'passed'

    $step = 'baselineRun'
    Invoke-Measurement 'baseline' $DurationSeconds
    $report.checks[$step] = 'passed'

    $step = 'candidateUpgrade'
    Invoke-Nsis $CandidateInstaller "/S /D=$install"
    $report.installations.candidate = Get-Installation $candidateVersion
    $app = 'tokenbar-windows.exe'
    if ($report.installations.candidate.coreSha256[$app] -eq $report.installations.baseline.coreSha256[$app]) {
        throw 'The candidate installation kept the 0.1.0 application executable.'
    }
    Assert-SettingsPreserved
    $report.checks[$step] = 'passed'

    $step = 'candidateRun'
    # Preserve the previous version's application data across the whole cycle.
    # Measurement isolates only the synthetic activity and WebView profiles.
    Invoke-Measurement 'candidate' $DurationSeconds
    $report.checks[$step] = 'passed'

    $step = 'candidateUninstall'
    Remove-Installation
    $report.checks[$step] = 'passed'

    $step = 'rollbackInstall'
    Invoke-Nsis $BaselineInstaller "/S /D=$install"
    $report.installations.rollback = Get-Installation $baselineVersion
    foreach ($file in $coreFiles) {
        if ($report.installations.rollback.coreSha256[$file] -ne $report.installations.baseline.coreSha256[$file]) {
            throw "The reinstalled 0.1.0 $file SHA-256 differs from the original installation."
        }
    }
    Assert-SettingsPreserved
    $report.checks[$step] = 'passed'

    $step = 'rollbackRun'
    Invoke-Measurement 'rollback' 15
    $report.checks[$step] = 'passed'

    $step = 'rollbackUninstall'
    Remove-Installation
    $report.retainedSettingsAndIdentity = $true
    $report.checks[$step] = 'passed'

    $step = 'cleanup'
    Remove-Item -LiteralPath $data, $sandbox -Recurse -Force
    $report.checks[$step] = 'passed'
    $report.status = 'passed'
} catch {
    $report.checks[$step] = 'failed'
    throw "TokenBar upgrade verification failed during $step. $($_.Exception.Message)"
} finally {
    $report['passedChecks'] = @($report.checks.Values | Where-Object { $_ -eq 'passed' }).Count
    $report['failedChecks'] = @($report.checks.Values | Where-Object { $_ -eq 'failed' }).Count
    $report['pendingChecks'] = @($report.checks.Values | Where-Object { $_ -eq 'pending' }).Count
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding utf8NoBOM
}
