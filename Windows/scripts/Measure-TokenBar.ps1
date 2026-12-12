#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallDirectory,
    [Parameter(Mandatory)][ValidateSet(15, 600)][int]$DurationSeconds,
    [Parameter(Mandatory)][ValidateSet('baseline', 'candidate', 'rollback')][string]$Label,
    [Parameter(Mandatory)][string]$EvidenceDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Performance measurement requires a disposable GitHub-hosted Windows runner.'
}

$runnerTemp = [IO.Path]::GetFullPath($env:RUNNER_TEMP)
$install = [IO.Path]::GetFullPath($InstallDirectory)
if (-not $install.StartsWith($runnerTemp.TrimEnd('\', '/') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The measured installation must be under the runner temporary directory.'
}
$data = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'com.wuruoye.tokenbar.windows'
$settingsFile = Join-Path $data 'settings.json'
if (-not (Test-Path -LiteralPath $settingsFile -PathType Leaf)) { throw 'The performance settings are missing.' }
$settingsHash = (Get-FileHash -LiteralPath $settingsFile).Hash
$config = Get-Content -Raw -LiteralPath $settingsFile | ConvertFrom-Json -AsHashtable
if ($config.refreshSeconds -ne 60 -or $config.recentLimit -ne 17 -or $config.taskbarPlatform -ne 'codex') {
    throw 'The performance settings must select Codex, a 60-second refresh, and 17 recent sessions.'
}
foreach ($key in 'showClaude', 'showGrok', 'showAntigravity', 'taskbarEnabled', 'syncEnabled', 'memoryEnabled', 'autostart') {
    if ($config[$key] -ne $false) { throw "The performance setting $key must be false." }
}
foreach ($key in 'showWorkbuddy', 'showZcode', 'checkForUpdates') {
    if ($config.ContainsKey($key) -and $config[$key] -ne $false) {
        throw "The performance setting $key must be false when present."
    }
}
foreach ($key in 'codexHome', 'claudeHome', 'grokHome', 'antigravityHome', 'workbuddyHome', 'zcodeHome', 'codexBinary') {
    if ($config[$key]) { throw "The performance setting $key must allow the synthetic environment override." }
}

# Create the application suspended so its first instruction and every child are
# inside a fresh job. CPU accounting persists after short-lived helpers exit.
if (-not ('TokenBarMeasureJob' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public sealed class TokenBarMeasureJob : IDisposable
{
    private const uint CreateSuspended = 0x0004;
    private const uint CreateUnicodeEnvironment = 0x0400;
    private const uint KillOnJobClose = 0x2000;
    private const int BasicAccounting = 1;
    private const int BasicProcessIdList = 3;
    private const int ExtendedLimit = 9;
    private const uint WaitTimeout = 258;

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimits
    {
        public long PerProcessTime, PerJobTime;
        public uint Flags;
        public UIntPtr MinimumWorkingSet, MaximumWorkingSet;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimits
    {
        public BasicLimits Basic;
        public ulong ReadOperations, WriteOperations, OtherOperations;
        public ulong ReadBytes, WriteBytes, OtherBytes;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemory, PeakJobMemory;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Accounting
    {
        public long TotalUserTime, TotalKernelTime, PeriodUserTime, PeriodKernelTime;
        public uint PageFaults, TotalProcesses, ActiveProcesses, TerminatedProcesses;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo
    {
        public uint Size;
        public IntPtr Reserved, Desktop, Title;
        public uint X, Y, XSize, YSize, XChars, YChars, Fill, Flags;
        public ushort ShowWindow, ReservedSize;
        public IntPtr Reserved2, StdIn, StdOut, StdErr;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo
    {
        public IntPtr Process, Thread;
        public int ProcessId, ThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryCounters
    {
        public uint Size, PageFaults;
        public UIntPtr PeakWorkingSet, WorkingSet;
        public UIntPtr PagedPeak, Paged, NonPagedPeak, NonPaged, Pagefile, PeakPagefile;
    }

    [DllImport("kernel32.dll", SetLastError = true, ExactSpelling = true)]
    private static extern IntPtr CreateJobObjectW(IntPtr attributes, IntPtr name);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(IntPtr job, int kind, ref ExtendedLimits value, int size);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool CreateProcessW(string app, StringBuilder command, IntPtr processAttributes,
        IntPtr threadAttributes, bool inheritHandles, uint flags, IntPtr environment, string directory,
        ref StartupInfo startup, out ProcessInfo process);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(IntPtr process, uint exitCode);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateJobObject(IntPtr job, uint exitCode);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint WaitForSingleObject(IntPtr item, uint milliseconds);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr item);
    [DllImport("kernel32.dll", EntryPoint = "QueryInformationJobObject", SetLastError = true)]
    private static extern bool QueryAccounting(IntPtr job, int kind, out Accounting value, int size, IntPtr returned);
    [DllImport("kernel32.dll", EntryPoint = "QueryInformationJobObject", SetLastError = true)]
    private static extern bool QueryProcessIds(IntPtr job, int kind, IntPtr value, int size, IntPtr returned);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint access, bool inherit, int processId);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool IsProcessInJob(IntPtr process, IntPtr job, out bool inJob);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool K32GetProcessMemoryInfo(IntPtr process, ref MemoryCounters value, uint size);

    private IntPtr job;
    private readonly IntPtr process;
    public int ProcessId { get; }

    private TokenBarMeasureJob(IntPtr job, ProcessInfo info)
    {
        this.job = job;
        process = info.Process;
        ProcessId = info.ProcessId;
    }

    public static TokenBarMeasureJob Start(ProcessStartInfo start)
    {
        var job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
        Check(job != IntPtr.Zero, "Create measurement job");
        var info = new ProcessInfo();
        var environment = IntPtr.Zero;
        try
        {
            var limits = new ExtendedLimits { Basic = new BasicLimits { Flags = KillOnJobClose } };
            Check(SetInformationJobObject(job, ExtendedLimit, ref limits, Marshal.SizeOf<ExtendedLimits>()),
                "Set measurement job limits");
            var variables = new SortedDictionary<string, string>(start.Environment, StringComparer.OrdinalIgnoreCase);
            var block = new StringBuilder();
            foreach (var pair in variables)
                block.Append(pair.Key).Append('=').Append(pair.Value).Append('\0');
            environment = Marshal.StringToHGlobalUni(block.Append('\0').ToString());
            var startup = new StartupInfo { Size = (uint)Marshal.SizeOf<StartupInfo>() };
            var command = new StringBuilder("\"" + start.FileName + "\" --background");
            Check(CreateProcessW(start.FileName, command, IntPtr.Zero, IntPtr.Zero, false,
                CreateSuspended | CreateUnicodeEnvironment, environment, start.WorkingDirectory, ref startup, out info),
                "Start installed TokenBar");
            Check(AssignProcessToJobObject(job, info.Process), "Assign TokenBar to its measurement job");
            Check(ResumeThread(info.Thread) != uint.MaxValue, "Resume TokenBar");
            return new TokenBarMeasureJob(job, info);
        }
        catch
        {
            if (info.Process != IntPtr.Zero)
            {
                TerminateProcess(info.Process, 1);
                WaitForSingleObject(info.Process, 5000);
                CloseHandle(info.Process);
            }
            CloseHandle(job);
            throw;
        }
        finally
        {
            if (environment != IntPtr.Zero) Marshal.FreeHGlobal(environment);
            if (info.Thread != IntPtr.Zero) CloseHandle(info.Thread);
        }
    }

    public void EnsureRunning()
    {
        if (WaitForSingleObject(process, 0) != WaitTimeout)
            throw new InvalidOperationException("The measured TokenBar process exited.");
    }

    public long CpuTicks()
    {
        var accounting = ReadAccounting();
        return accounting.TotalUserTime + accounting.TotalKernelTime;
    }

    public ulong WorkingSetBytes()
    {
        var capacity = 16;
        while (true)
        {
            var bytes = 8 + IntPtr.Size * capacity;
            var buffer = Marshal.AllocHGlobal(bytes);
            try
            {
                if (QueryProcessIds(job, BasicProcessIdList, buffer, bytes, IntPtr.Zero))
                {
                    ulong total = 0;
                    var count = Marshal.ReadInt32(buffer, 4);
                    for (var index = 0; index < count; index++)
                    {
                        var pid = Marshal.ReadIntPtr(buffer, 8 + IntPtr.Size * index).ToInt32();
                        total += ReadWorkingSet(pid);
                    }
                    return total;
                }
                Check(Marshal.GetLastWin32Error() == 234, "List measurement job processes"); // ERROR_MORE_DATA
                capacity *= 2;
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }
    }

    public void Dispose()
    {
        if (job == IntPtr.Zero) return;
        try
        {
            Check(TerminateJobObject(job, 0), "Terminate measurement job");
            var deadline = Environment.TickCount64 + 5000;
            while (ReadAccounting().ActiveProcesses != 0)
            {
                if (Environment.TickCount64 >= deadline)
                    throw new InvalidOperationException("Measurement job did not exit within five seconds.");
                Thread.Sleep(50);
            }
        }
        finally
        {
            CloseHandle(job);
            job = IntPtr.Zero;
            CloseHandle(process);
        }
    }

    private Accounting ReadAccounting()
    {
        Check(QueryAccounting(job, BasicAccounting, out var value, Marshal.SizeOf<Accounting>(), IntPtr.Zero),
            "Read measurement job accounting");
        return value;
    }

    private ulong ReadWorkingSet(int pid)
    {
        // Processes may exit between PID enumeration and sampling. Membership
        // is checked against the handle, so PID reuse never adds another job.
        var member = OpenProcess(0x0410, false, pid); // PROCESS_QUERY_INFORMATION | PROCESS_VM_READ
        if (member == IntPtr.Zero) return 0;
        try
        {
            var counters = new MemoryCounters { Size = (uint)Marshal.SizeOf<MemoryCounters>() };
            return IsProcessInJob(member, job, out var inJob) && inJob
                && K32GetProcessMemoryInfo(member, ref counters, counters.Size)
                ? counters.WorkingSet.ToUInt64() : 0;
        }
        finally
        {
            CloseHandle(member);
        }
    }

    private static void Check(bool success, string operation)
    {
        if (!success) throw new Win32Exception(Marshal.GetLastWin32Error(), operation);
    }
}
'@
}

function New-CodexTurn {
    param([DateTimeOffset]$Finished, [int]$Turn)
    $started = @{
        timestamp = $Finished.AddMilliseconds(-1100).ToString('o')
        type = 'event_msg'
        payload = @{ type = 'task_started'; turn_id = "synthetic-$Turn" }
    } | ConvertTo-Json -Compress
    $context = @{
        timestamp = $Finished.AddSeconds(-1).ToString('o')
        type = 'turn_context'
        payload = @{ model = 'gpt-5.2'; turn_id = "synthetic-$Turn" }
    } | ConvertTo-Json -Compress
    $response = @{
        timestamp = $Finished.AddMilliseconds(-100).ToString('o')
        type = 'response_item'
        payload = @{ type = 'message'; role = 'assistant' }
    } | ConvertTo-Json -Compress
    $usage = @{
        timestamp = $Finished.ToString('o')
        type = 'event_msg'
        payload = @{
            type = 'token_count'
            info = @{
                last_token_usage = @{ input_tokens = 1000; cached_input_tokens = 200; output_tokens = 60; reasoning_output_tokens = 10; total_tokens = 1060 }
                total_token_usage = @{ input_tokens = (1000 * $Turn); cached_input_tokens = (200 * $Turn); output_tokens = (60 * $Turn); reasoning_output_tokens = (10 * $Turn); total_tokens = (1060 * $Turn) }
            }
        }
    } | ConvertTo-Json -Compress -Depth 5
    return "$started`n$context`n$response`n$usage`n"
}

function New-CodexSession {
    param([string]$SessionsRoot, [DateTimeOffset]$Opened, [int]$Session)
    $id = '00000000-0000-4000-8000-{0:d12}' -f $Session
    $directory = Join-Path $SessionsRoot ($Opened.ToString('yyyy/MM/dd'))
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $file = Join-Path $directory ('rollout-' + $Opened.ToString('yyyy-MM-ddTHH-mm-ss') + '-' + $id + '.jsonl')
    $meta = @{
        timestamp = $Opened.ToString('o')
        type = 'session_meta'
        payload = @{ id = $id; timestamp = $Opened.ToString('o'); model_provider = 'openai'; source = 'cli' }
    } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($file, "$meta`n")
    return $file
}

function Get-LifecycleEntries {
    param([string]$Path, [int]$ProcessId, [DateTimeOffset]$Launched)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $reader = [IO.StreamReader]::new([IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete'))
    try {
        $content = $reader.ReadToEnd()
    } finally {
        $reader.Dispose()
    }
    $lastNewline = $content.LastIndexOf("`n")
    if ($lastNewline -lt 0) { return }
    foreach ($line in $content.Substring(0, $lastNewline).Split("`n")) {
        # The runner log can include an earlier process. Keep only the fields
        # needed for the current measurement and never emit a raw record.
        if ($line -notmatch '"event":"(settings-loaded|panic|primary-ready|refresh-finished)"') { continue }
        try {
            $entry = $line | ConvertFrom-Json -AsHashtable
        } catch {
            throw 'Invalid lifecycle record while measuring the installed application.'
        }
        if ($entry.pid -ne $ProcessId) { continue }
        $time = [DateTimeOffset]$entry.time
        if ($time -ge $Launched) {
            [pscustomobject]@{ Event = $entry.event; Time = $time; Fields = $entry.fields }
        }
    }
}

function Get-Boundary {
    param([TokenBarMeasureJob]$Job, [Diagnostics.Stopwatch]$Clock)
    $Job.EnsureRunning()
    [pscustomobject]@{
        Seconds = $Clock.Elapsed.TotalSeconds
        Time = [DateTimeOffset]::UtcNow
        CpuTicks = $Job.CpuTicks()
        WorkingSetBytes = $Job.WorkingSetBytes()
    }
}

function Measure-Window {
    param(
        [TokenBarMeasureJob]$Job, [Diagnostics.Stopwatch]$Clock, [pscustomobject]$Start,
        [int]$Seconds, [string]$SessionsRoot, [int]$ActiveSession
    )
    $sampleInterval = 1
    $appendInterval = 10
    $bytesPerMiB = 1024 * 1024
    $deadline = $Start.Seconds + $Seconds
    $nextSample = $Start.Seconds + $sampleInterval
    $nextAppend = if ($SessionsRoot) { $Start.Seconds } else { $deadline }
    $appends = 0
    $appendFile = $null
    $samples = [Collections.Generic.List[double]]::new()
    $samples.Add($Start.WorkingSetBytes / $bytesPerMiB)
    while (($elapsed = $Clock.Elapsed.TotalSeconds) -lt $deadline) {
        if ($elapsed -ge $nextAppend) {
            $Job.EnsureRunning()
            $appends++
            $finished = [DateTimeOffset]::UtcNow
            if ($appends -eq 1) {
                $appendFile = New-CodexSession $SessionsRoot ($finished.AddSeconds(-2)) $ActiveSession
            }
            [IO.File]::AppendAllText($appendFile, (New-CodexTurn $finished $appends))
            $nextAppend += $appendInterval
        }
        if ($elapsed -ge $nextSample) {
            $Job.EnsureRunning()
            $samples.Add($Job.WorkingSetBytes() / $bytesPerMiB)
            $nextSample += $sampleInterval
        }
        $wake = [Math]::Min($deadline, [Math]::Min($nextSample, $nextAppend))
        $wait = [Math]::Ceiling(($wake - $Clock.Elapsed.TotalSeconds) * 1000)
        if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
    }
    $end = Get-Boundary $Job $Clock
    $samples.Add($end.WorkingSetBytes / $bytesPerMiB)
    [pscustomobject]@{ Start = $Start; End = $end; Samples = $samples; Appends = $appends }
}

function Get-Median {
    param([double[]]$Values)
    if ($Values.Count -eq 0) { return $null }
    [Array]::Sort($Values)
    $middle = [int][Math]::Floor($Values.Count / 2)
    if ($Values.Count % 2) { return $Values[$middle] }
    return ($Values[$middle - 1] + $Values[$middle]) / 2
}

function Get-WindowMetrics {
    param([pscustomobject]$Window, [object[]]$Refreshes)
    $duration = $Window.End.Seconds - $Window.Start.Seconds
    $cpu = ($Window.End.CpuTicks - $Window.Start.CpuTicks) / [TimeSpan]::TicksPerSecond
    $finished = @($Refreshes | Where-Object { $_.Time -ge $Window.Start.Time -and $_.Time -lt $Window.End.Time })
    $completed = @($finished | Where-Object { $_.Fields.success })
    $durations = @($completed | ForEach-Object { [double]$_.Fields.elapsedMs } | Sort-Object)
    $p95 = if ($durations.Count) { $durations[[int][Math]::Ceiling(0.95 * $durations.Count) - 1] }
    $first = $Window.Samples[0]
    $last = $Window.Samples[$Window.Samples.Count - 1]
    [ordered]@{
        durationSeconds = [Math]::Round($duration, 3)
        cpuSeconds = [Math]::Round($cpu, 4)
        singleCoreCpuPercent = [Math]::Round(100 * $cpu / $duration, 4)
        refreshCommittedCount = $completed.Count
        refreshFailedCount = $finished.Count - $completed.Count
        refreshMedianMilliseconds = Get-Median $durations
        refreshP95Milliseconds = $p95
        workingSetSampleCount = $Window.Samples.Count
        firstWorkingSetMiB = [Math]::Round($first, 2)
        medianWorkingSetMiB = [Math]::Round((Get-Median ($Window.Samples.ToArray())), 2)
        peakWorkingSetMiB = [Math]::Round(($Window.Samples | Measure-Object -Maximum).Maximum, 2)
        lastWorkingSetMiB = [Math]::Round($last, 2)
        workingSetDeltaMiB = [Math]::Round($last - $first, 2)
        appendedRecords = $Window.Appends
    }
}

$root = Join-Path $runnerTemp ('TokenBarMeasurement-' + [guid]::NewGuid().ToString('N'))
$job = $null
try {
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $install 'tokenbar-windows.exe'))
    $start.WorkingDirectory = $install
    foreach ($key in 'CODEX_HOME', 'CLAUDE_CONFIG_DIR', 'GROK_HOME', 'ANTIGRAVITY_HOME', 'ZCODE_DATA_BASE_DIR', 'WORKBUDDY_CONFIG_DIR', 'WEBVIEW2_USER_DATA_FOLDER', 'TOKENBAR_PRICING_CACHE_DIR') {
        $start.Environment[$key] = Join-Path $root $key
        [IO.Directory]::CreateDirectory($start.Environment[$key]) | Out-Null
    }
    $proxy = 'http://127.0.0.1:9'
    foreach ($key in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY') { $start.Environment[$key] = $proxy }
    $start.Environment['NO_PROXY'] = ''
    $start.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = "--proxy-server=$proxy"
    $helper = Join-Path $install 'tokenbar-helper.exe'
    if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) { throw 'The installed TokenBar Helper is missing.' }
    $start.Environment['CODEX_CLI_PATH'] = $helper

    # Both versions receive the same corpus shape, token counts and write
    # cadence. The starting records predate the 60-second activity window.
    $sessionCount = 120
    $turnCount = 32
    $origin = [DateTimeOffset]::new([DateTime]::UtcNow.Date.AddDays(-1).AddHours(12), [TimeSpan]::Zero)
    $sessions = Join-Path $start.Environment['CODEX_HOME'] 'sessions'
    for ($session = 1; $session -le $sessionCount; $session++) {
        $opened = $origin.AddMinutes(-$session)
        $file = New-CodexSession $sessions $opened $session
        $records = [Text.StringBuilder]::new()
        for ($turn = 1; $turn -le $turnCount; $turn++) {
            [void]$records.Append((New-CodexTurn ($opened.AddSeconds(2 * $turn)) $turn))
        }
        [IO.File]::AppendAllText($file, $records.ToString())
    }

    $log = Join-Path $data 'logs/runtime.log'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $launched = [DateTimeOffset]::UtcNow
    $job = [TokenBarMeasureJob]::Start($start)
    $initial = $null
    $primary = $null
    $settingsLoaded = $null
    while ($clock.Elapsed.TotalSeconds -lt 150) {
        $job.EnsureRunning()
        $entries = @(Get-LifecycleEntries $log $job.ProcessId $launched)
        if ($entries | Where-Object Event -eq 'panic') { throw 'The measured application recorded a startup panic.' }
        $settingsLoaded = $entries | Where-Object Event -eq 'settings-loaded' | Select-Object -First 1
        if ($settingsLoaded -and ($settingsLoaded.Fields.loadError -ne $false -or $settingsLoaded.Fields.syncEnabled -ne $false)) {
            throw 'The measured application did not accept the performance settings with sync disabled.'
        }
        $primary = $entries | Where-Object Event -eq 'primary-ready' | Select-Object -First 1
        $initial = $entries | Where-Object { $_.Event -eq 'refresh-finished' -and $_.Fields.success } | Select-Object -First 1
        if ($settingsLoaded -and $primary -and $initial) { break }
        Start-Sleep -Milliseconds 250
    }
    if (-not ($settingsLoaded -and $primary -and $initial)) {
        throw 'The measured application did not report readiness and a successful startup refresh.'
    }

    $idle = Measure-Window -Job $job -Clock $clock -Start (Get-Boundary $job $clock) -Seconds $DurationSeconds
    $active = Measure-Window -Job $job -Clock $clock -Start $idle.End -Seconds $DurationSeconds -SessionsRoot $sessions -ActiveSession ($sessionCount + 1)
    $entries = @(Get-LifecycleEntries $log $job.ProcessId $launched)
    if ($entries | Where-Object Event -eq 'panic') { throw 'The measured application recorded a panic.' }
    $refreshes = @($entries | Where-Object Event -eq 'refresh-finished')
    if ((Get-FileHash -LiteralPath $settingsFile).Hash -ne $settingsHash) {
        throw 'The measured application rewrote its pre-existing settings.'
    }
    $metrics = [ordered]@{
        schemaVersion = 1
        label = $Label
        runKind = if ($DurationSeconds -eq 600) { 'comparison' } else { 'smoke' }
        requestedPhaseSeconds = $DurationSeconds
        fixture = [ordered]@{
            sessionCount = $sessionCount
            initialUsageRecords = $sessionCount * $turnCount
            appendIntervalSeconds = 10
        }
        startup = [ordered]@{
            readyMilliseconds = [Math]::Round(([Math]::Max(($primary.Time - $launched).TotalMilliseconds, ($initial.Time - $launched).TotalMilliseconds)), 2)
            initialRefreshMilliseconds = $initial.Fields.elapsedMs
        }
        phases = [ordered]@{
            idle = Get-WindowMetrics $idle $refreshes
            active = Get-WindowMetrics $active $refreshes
        }
        measurement = [ordered]@{
            cpu = 'Job user and kernel time, including exited children. 100% is one fully used core.'
            workingSet = 'Sum of sampled job-member working sets, including shared pages in each member. Short-lived or unavailable members can fall between samples.'
            workingSetIntervalSeconds = 1
            refresh = 'Successful refresh-finished events, grouped by completion time. Legacy refresh includes quota lookup. P95 uses nearest rank.'
        }
    }
} finally {
    try {
        if ($null -ne $job) { $job.Dispose() }
    } finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

[IO.Directory]::CreateDirectory($EvidenceDirectory) | Out-Null
$failures = @(
    if ($DurationSeconds -eq 600) {
        if ($metrics.phases.active.refreshCommittedCount -eq 0) { 'no-successful-active-refresh' }
        if ([Math]::Abs($metrics.phases.active.appendedRecords - 60) -gt 1) { 'active-append-count-out-of-range' }
        if ($metrics.phases.idle.refreshFailedCount -gt 0 -or $metrics.phases.active.refreshFailedCount -gt 0) { 'refresh-failed' }
    }
)
$metrics.validation = [ordered]@{ passed = $failures.Count -eq 0; failures = $failures }
$metrics | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $EvidenceDirectory "$Label-metrics.json") -Encoding utf8NoBOM
if ($failures.Count) { throw ('Performance measurement validation failed: ' + ($failures -join ', ')) }
