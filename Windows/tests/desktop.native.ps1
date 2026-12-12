# Read-only desktop inspection, plus a guarded click on the isolated test app.
[CmdletBinding()]
param([ValidateSet('probe','click')][string]$Mode = 'probe', [int]$OwnerPid,
      [long]$WindowId, [int]$X, [int]$Y)

$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public static class TestDesktop {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int left, top, right, bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int x, y; }
    public class Window {
        public long hwnd, parent, hitAtCenter;
        public uint pid, exStyle;
        public string className;
        public bool visible;
        public Rect rect;
    }

    private delegate bool VisitWindow(IntPtr window, IntPtr data);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern IntPtr FindWindow(string className, string text);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect bounds);
    [DllImport("user32.dll")] private static extern IntPtr GetParent(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint owner);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder name, int length);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPhysicalPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetWindowLongPtrW(IntPtr window, int index);
    [DllImport("user32.dll")] private static extern bool EnumChildWindows(IntPtr window, VisitWindow visitor, IntPtr context);
    [DllImport("user32.dll")] private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] private static extern IntPtr GetThreadDesktop(uint thread);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder buffer, int size, out int used);
    [DllImport("user32.dll")] private static extern bool CloseDesktop(IntPtr handle);
    [DllImport("user32.dll")] private static extern bool GetPhysicalCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern bool SetPhysicalCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    private static string DesktopName(IntPtr handle) {
        var name = new StringBuilder(256);
        int used;
        return GetUserObjectInformation(handle, 2, name, name.Capacity * 2, out used) ? name.ToString() : "";
    }

    public static string CheckDesktop() {
        if (!Environment.UserInteractive || Process.GetCurrentProcess().SessionId == 0) return "No interactive Windows session.";
        IntPtr input = OpenInputDesktop(0, false, 1);
        if (input == IntPtr.Zero) return "The input desktop is unavailable or locked.";
        try {
            string current = DesktopName(GetThreadDesktop(GetCurrentThreadId()));
            string active = DesktopName(input);
            if (current != "Default" || active != current) return "The runner is not on the active default desktop.";
        } finally { CloseDesktop(input); }
        return "";
    }

    private static Window Describe(IntPtr hwnd) {
        var name = new StringBuilder(128);
        GetClassName(hwnd, name, name.Capacity);
        uint owner;
        GetWindowThreadProcessId(hwnd, out owner);
        Rect rect;
        GetWindowRect(hwnd, out rect);
        var center = new Point { x = (rect.left + rect.right) / 2, y = (rect.top + rect.bottom) / 2 };
        return new Window {
            hwnd = hwnd.ToInt64(), parent = GetParent(hwnd).ToInt64(), pid = owner,
            visible = IsWindowVisible(hwnd), className = name.ToString(), rect = rect,
            exStyle = unchecked((uint)GetWindowLongPtrW(hwnd, -20).ToInt64()),
            hitAtCenter = WindowFromPhysicalPoint(center).ToInt64()
        };
    }

    public static Window[] Windows() {
        SetThreadDpiAwarenessContext(new IntPtr(-4)); // Per-monitor V2, this thread only.
        IntPtr shell = FindWindow("Shell_TrayWnd", null);
        if (shell == IntPtr.Zero) return new Window[0];
        var windows = new List<Window> { Describe(shell) };
        EnumChildWindows(shell, (child, _) => { windows.Add(Describe(child)); return true; }, IntPtr.Zero);
        return windows.ToArray();
    }

    public static bool Click(long window, uint owner, int x, int y) {
        if (CheckDesktop() != "") return false;
        SetThreadDpiAwarenessContext(new IntPtr(-4));
        IntPtr target = new IntPtr(window);
        var rect = Describe(target);
        var point = new Point { x = x, y = y };
        if (!String.Equals(rect.className, "Button", StringComparison.OrdinalIgnoreCase) || !rect.visible || rect.pid != owner ||
            x < rect.rect.left || x >= rect.rect.right || y < rect.rect.top || y >= rect.rect.bottom ||
            WindowFromPhysicalPoint(point) != target) return false;
        Point previous;
        if (!GetPhysicalCursorPos(out previous) || !SetPhysicalCursorPos(x, y)) return false;
        try {
            if (WindowFromPhysicalPoint(point) != target) return false;
            mouse_event(2, 0, 0, 0, UIntPtr.Zero);
            mouse_event(4, 0, 0, 0, UIntPtr.Zero);
            System.Threading.Thread.Sleep(100);
            return true;
        } finally { SetPhysicalCursorPos(previous.x, previous.y); }
    }
}
'@

if ($Mode -eq 'click') {
    if ($env:GITHUB_ACTIONS -ne 'true' -or $env:TOKENBAR_NATIVE_IDENTIFIER -notmatch '^com\.wuruoye\.tokenbar\.native\.test\.[a-f0-9]{32}$') {
        throw 'Physical click requires the isolated GitHub Actions verification run.'
    }
    $target = Get-Process -Id $OwnerPid -ErrorAction Stop
    if ($target.Path -ne $env:TOKENBAR_NATIVE_EXE) { throw 'The click target is not the disposable test executable.' }
    if (-not [TestDesktop]::Click($WindowId, $OwnerPid, $X, $Y)) {
        throw 'The exact physical click point no longer belongs to the expected native button.'
    }
    return
}
$reason = [TestDesktop]::CheckDesktop()
$windows = @([TestDesktop]::Windows())
if (-not $reason) {
    if ($windows.Count -eq 0) { $reason = 'Explorer Shell_TrayWnd is absent.' }
    else {
        $shell = $windows[0]
        if (-not $shell.visible -or $shell.rect.right -le $shell.rect.left -or $shell.rect.bottom -le $shell.rect.top) {
            $reason = 'Explorer taskbar is hidden or has no usable geometry.'
        }
    }
}
@{ reason = $reason; windows = $windows } | ConvertTo-Json -Depth 6 -Compress
