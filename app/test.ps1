# Tests the tray program without touching Explorer. It builds a copy whose window classes are
# renamed, so that XAML Diagnostics is aimed at a window of this script instead of the taskbar.
# Part "host" uses a program with XAML taskbars of its own in place of Explorer.
param([Parameter(Mandatory)][string]$Blood, [Parameter(Mandatory)][string]$Clang, [ValidateSet('all', 'tray', 'attach', 'host')][string]$Part = 'all')
$ErrorActionPreference = 'Stop'
$prefix = "BloodTBTest$PID"  # its own class names, so parts can run side by side
$dir = Join-Path ([IO.Path]::GetTempPath()) "bloodtb-test-$PID"
[void](New-Item -ItemType Directory $dir)
Copy-Item "$PSScriptRoot\*.blood", "$PSScriptRoot\build.ps1" $dir
$src = Get-Content "$dir\main.blood" -Raw
$names = @{
    '"BloodTB.App"' = "`"$prefix.App`""; '"BloodTB.Tap"' = "`"$prefix.Tap`""
    '"Shell_TrayWnd"' = "`"$prefix.Tray`""; '"bloodtb_tap.dll"' = "`"$prefix.dll`""; 'CRASH_MS: i64 = 30000' = 'CRASH_MS: i64 = 2500'
}
# Only the attach part needs an endpoint that doesn't exist.
if ($Part -ne 'host') { $names['"VisualDiagConnection"'] = '"VisualDiagConnection9"' }
foreach ($r in $names.GetEnumerator() | ForEach-Object { , @($_.Key, $_.Value) }) {
    if (-not $src.Contains($r[0])) { throw "main.blood has no $($r[0]) to rename" }
    $src = $src.Replace($r[0], $r[1])
}
Set-Content "$dir\main.blood" $src -NoNewline
$Exe = "$dir\bloodtb-test.exe"
& "$dir\build.ps1" -Blood $Blood -Clang $Clang -Out $Exe
Add-Type -Namespace T -Name U -MemberDefinition @'
[DllImport("user32", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowW(string c, string t);
[DllImport("user32", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowExW(IntPtr p, IntPtr a, string c, string t);
[DllImport("user32")] public static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
[DllImport("user32")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32")] public static extern int GetMenuItemCount(IntPtr m);
[DllImport("user32", CharSet=CharSet.Unicode)] public static extern int GetMenuStringW(IntPtr m, uint i, System.Text.StringBuilder s, int n, uint f);
[DllImport("user32", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32", CharSet=CharSet.Unicode)] public static extern uint RegisterWindowMessageW(string s);
[DllImport("user32")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("shell32")] public static extern int Shell_NotifyIconGetRect(byte[] id, out System.Drawing.Rectangle r);
'@ -ReferencedAssemblies System.Drawing.Primitives
$script:failed = 0
$any = [NullString]::Value  # a plain $null would reach the API as an empty title
function Check([string]$what, [bool]$ok, $detail = '') { if (-not $ok) { $script:failed++ }; "{0} {1} {2}" -f ($ok ? 'PASS' : 'FAIL'), $what, $detail }
function Wait-For([scriptblock]$f, [int]$ms = 5000) { $t = [Diagnostics.Stopwatch]::StartNew(); while ($t.ElapsedMilliseconds -lt $ms) { $r = & $f; if ($r) { return $r }; Start-Sleep -Milliseconds 30 }; $null }
function Find-Own($proc, $class) { $h = [IntPtr]::Zero; while (($h = [T.U]::FindWindowExW(0, $h, $class, $any)) -ne 0) { $o = 0; [void][T.U]::GetWindowThreadProcessId($h, [ref]$o); if ($o -eq $proc.Id) { return $h } }; $null }
# NOTIFYICONIDENTIFIER { cbSize, hWnd, uID, guid }: S_OK while the icon is in the tray.
function Test-Icon($hwnd) { $b = [byte[]]::new(40); [BitConverter]::GetBytes(40).CopyTo($b, 0); [BitConverter]::GetBytes([long]$hwnd).CopyTo($b, 8); [BitConverter]::GetBytes(1).CopyTo($b, 16); $r = [Drawing.Rectangle]::Empty; [T.U]::Shell_NotifyIconGetRect($b, [ref]$r) -ge 0 }
function Start-App { $p = Start-Process $Exe -PassThru; [void]$p.Handle; $h = Wait-For { Find-Own $p "$prefix.App" }; $p; $h }

$procs = @()
try {
    if ($Part -in 'all', 'tray') {
    $p, $h = Start-App; $procs += $p
    Check 'app window exists, hidden' ($h -and -not [T.U]::IsWindowVisible($h)) "hwnd=$h"
    Check 'tray icon present' ([bool](Wait-For { Test-Icon $h }))
    Start-Sleep 1; $p.Refresh()
    "     idle: threads=$($p.Threads.Count) private=$([int]($p.PrivateMemorySize64/1KB))K cpu=$($p.TotalProcessorTime.TotalMilliseconds)ms"
    $q = Start-Process $Exe -PassThru -Wait
    Check 'second instance exits 0' ($q.ExitCode -eq 0 -and -not $p.HasExited) "exit=$($q.ExitCode)"
    [void][T.U]::SendMessageW($h, [T.U]::RegisterWindowMessageW('TaskbarCreated'), 0, 0)
    Check 'survives TaskbarCreated, icon still there' (-not $p.HasExited -and (Test-Icon $h))
    $c, $ch = Start-App; $procs += $c  # refused as a second instance unless the first is gone
    Check 'still one instance' ($c.WaitForExit(3000) -and $c.ExitCode -eq 0)
    [void][T.U]::PostMessageW($h, 0x10, 0, 0)
    Check 'WM_CLOSE: exit 0' ($p.WaitForExit(5000) -and $p.ExitCode -eq 0) "exit=$($p.ExitCode)"
    Check 'window and icon gone' ([T.U]::FindWindowW("$prefix.App", $any) -eq 0 -and -not (Test-Icon $h))

    foreach ($click in @{ n = 'right'; m = 0x205 }, @{ n = 'left'; m = 0x202 }) {
        $p, $h = Start-App; $procs += $p
        [void][T.U]::PostMessageW($h, 0x8001, 1, $click.m)
        $m = Wait-For { Find-Own $p '#32768' }
        $menu = $m ? [T.U]::SendMessageW($m, 0x1E1, 0, 0) : [IntPtr]::Zero
        $s = [Text.StringBuilder]::new(64); [void][T.U]::GetMenuStringW($menu, 0, $s, 64, 0x400)
        Check "$($click.n) click: menu is one item" ([T.U]::GetMenuItemCount($menu) -eq 1 -and "$s" -eq 'Quit') "items=$([T.U]::GetMenuItemCount($menu)) text='$s'"
        [void][T.U]::PostMessageW($h, 0x100, 0x28, 0); [void][T.U]::PostMessageW($h, 0x100, 0x0D, 0)
        Check 'choosing Quit: exit 0, icon gone' ($p.WaitForExit(5000) -and $p.ExitCode -eq 0 -and -not (Test-Icon $h)) "exit=$($p.ExitCode)"
    }

    }
    if ($Part -in 'all', 'attach') {
    # A real InitializeXamlDiagnosticsEx call, aimed at a process of ours that has no XAML.
    Set-Content "$dir\target.ps1" @"
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class W {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct WC { public uint style; public IntPtr proc; public int a, b; public IntPtr inst, icon, cursor, brush; public string menu, name; }
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern ushort RegisterClassW(ref WC c);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowExW(uint e, string c, string t, uint s, int x, int y, int w, int h, IntPtr p, IntPtr m, IntPtr i, IntPtr l);
    [DllImport("user32")] static extern int GetMessageW(byte[] m, IntPtr h, uint a, uint b);
    [DllImport("user32")] static extern IntPtr DispatchMessageW(byte[] m);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandleW(string n);
    [DllImport("kernel32", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr m, string n);
    public static void Run(string name) {
        var c = new WC { proc = GetProcAddress(GetModuleHandleW("user32"), "DefWindowProcW"), name = name };
        RegisterClassW(ref c);
        CreateWindowExW(0, name, null, 0, 0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        var m = new byte[48];
        while (GetMessageW(m, IntPtr.Zero, 0, 0) > 0) DispatchMessageW(m);
    }
}
'@
[W]::Run('$prefix.Tray')
"@
    $t = Start-Process pwsh -ArgumentList '-NoProfile', '-File', "`"$dir\target.ps1`"" -WindowStyle Hidden -PassThru; $procs += $t
    if (-not (Wait-For { [T.U]::FindWindowW("$prefix.Tray", $any) -ne 0 } 20000)) { throw 'no test target window' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $p, $h = Start-App; $procs += $p
    Check 'responsive while retrying' ([T.U]::SendMessageW($h, 0, 0, 0) -eq 0 -and -not $p.HasExited)
    $box = Wait-For { Find-Own $p '#32770' } 30000
    $s = [Text.StringBuilder]::new(256)
    if ($box) { [void][T.U]::GetWindowTextW([T.U]::FindWindowExW($box, 0, 'Static', $any), $s, 256); if (-not "$s") { $c = [T.U]::FindWindowExW($box, [T.U]::FindWindowExW($box, 0, 'Static', $any), 'Static', $any); [void][T.U]::GetWindowTextW($c, $s, 256) } }
    Check 'failure box after 20 tries' ("$s" -match 'HRESULT 0x[0-9A-F]{8}') "after $($clock.ElapsedMilliseconds)ms: $s"
    if ($box) { [void][T.U]::PostMessageW($box, 0x10, 0, 0) }
    Check 'then exit 1' ($p.WaitForExit(5000) -and $p.ExitCode -eq 1) "exit=$($p.ExitCode)"
    }
    if ($Part -eq 'host') {
    & "$PSScriptRoot\..\tap\test\build.ps1" -Blood $Blood -Clang $Clang -Prefix $prefix -Dir $dir
    $dll = "$dir\$prefix.dll"
    function Start-HostApp { $script:procs += ($x = Start-Process "$dir\host.exe" -ArgumentList $prefix -PassThru); [void](Wait-For { [T.U]::FindWindowW("$prefix.Other", $any) -ne 0 } 10000); Start-Sleep -Milliseconds 700; $x }
    function Test-Loaded { $taskbars.Refresh(); [bool]($taskbars.Modules.ModuleName -eq "$prefix.dll") }
    function Send-Host([string]$window, [int]$msg, [int]$w = 0) { [int][T.U]::SendMessageW([T.U]::FindWindowW("$prefix.$window", $any), $msg, $w, 0) }
    # 0x8064 returns 1: all clear, 2: all original. 0x8065 replaces the second thread's XAML. 0x8066 keeps changing the tree.
    $clear = { (Send-Host Tray 0x8064) -eq 1 -and (Test-Loaded) }; $normal = { (Send-Host Tray 0x8064) -eq 2 }
    function Measure-Wait($f) { $c = [Diagnostics.Stopwatch]::StartNew(); $ok = Wait-For $f 10000; [bool]$ok; "$($c.ElapsedMilliseconds)ms" }
    function Stop-App([switch]$Kill) { if ($Kill) { $p.Kill() } else { [void][T.U]::PostMessageW($h, 0x10, 0, 0) }; [void]$p.WaitForExit(5000) }
    $taskbars = Start-HostApp
    $p, $h = Start-App; $procs += $p
    $ok, $ms = Measure-Wait $clear; Check 'both taskbars clear' $ok $ms
    if (-not $ok) { throw 'the DLL does not work in the test host, so the rest says nothing' }
    [void][T.U]::SendMessageW($h, [T.U]::RegisterWindowMessageW('TaskbarCreated'), 0, 0)
    Start-Sleep 1; Check 'TaskbarCreated from the same process changes nothing' ((& $clear) -and -not $p.HasExited)
    Stop-App; $ok, $ms = Measure-Wait $normal; Check 'Quit: taskbars normal, DLL stays, idle' ($ok -and $p.ExitCode -eq 0 -and (Test-Loaded)) $ms

    # Off and on while elements come and go and the other thread's XAML is replaced.
    $bad = 0; $rounds = 40
    foreach ($n in 1..$rounds) {
        foreach ($w in 'Tray', 'Other') { [void](Send-Host $w 0x8066 ($n % 2)) }
        [void](Send-Host Other 0x8065)
        $p, $h = Start-App; $procs += $p
        if (-not (Measure-Wait $clear)[0]) { $bad++ }
        [void](Send-Host Other 0x8065)
        Stop-App -Kill:($n % 3 -eq 0)
        if (-not (Measure-Wait $normal)[0] -or -not (Test-Loaded)) { $bad++ }
        if ($taskbars.HasExited) { $bad++; break }
    }
    foreach ($w in 'Tray', 'Other') { [void](Send-Host $w 0x8066 0) }
    Check "$rounds times off and on" ($bad -eq 0) "failed: $bad"

    $p, $h = Start-App; $procs += $p; [void](Measure-Wait $clear)
    Stop-App -Kill
    $p, $h = Start-App; $procs += $p  # the DLL may not have noticed the end of the killed one yet
    Start-Sleep 1; Check 'killed and started again at once: clear' (& $clear)

    # Ask XAML for a second subscription, the way version 0.2.0 did. Each one that gets through opens a window.
    Add-Type -Namespace T -Name X -MemberDefinition '[DllImport("Windows.UI.Xaml", CharSet=CharSet.Unicode)] public static extern int InitializeXamlDiagnosticsEx(string e, int pid, string d, string tap, Guid clsid, string data);'
    $hr = [T.X]::InitializeXamlDiagnosticsEx('VisualDiagConnection1', $taskbars.Id, $any, $dll, '7B1F0C52-3D6E-4E0B-9A57-2C8D1E64B0F1', $any)
    Start-Sleep 1; $subscribed = 0; $w = [IntPtr]::Zero
    while (($w = [T.U]::FindWindowExW(-3, $w, "$prefix.Tap", $any)) -ne 0) { $subscribed++ }
    Check 'a second subscription is refused' ($subscribed -eq 1 -and (& $clear)) ("subscribed {0} times, HRESULT 0x{1:X8}" -f $subscribed, $hr)
    Stop-App; $ok, $ms = Measure-Wait $normal; Check 'and Quit still works' $ok $ms
    Check 'the host survived all of it' (-not $taskbars.HasExited)

    $p, $h = Start-App; $procs += $p; [void](Measure-Wait $clear)
    Start-Sleep 3; $taskbars.Kill(); $taskbars.WaitForExit(); $taskbars = Start-HostApp
    [void][T.U]::PostMessageW($h, [T.U]::RegisterWindowMessageW('TaskbarCreated'), 0, 0)
    $ok, $ms = Measure-Wait $clear; Check 'Explorer restarts later: attaches again' ($ok -and -not $p.HasExited) $ms
    $taskbars.Kill(); $taskbars.WaitForExit(); $taskbars = Start-HostApp
    [void][T.U]::PostMessageW($h, [T.U]::RegisterWindowMessageW('TaskbarCreated'), 0, 0)
    $box = Wait-For { Find-Own $p '#32770' }
    if ($box) { [void][T.U]::PostMessageW($box, 0x10, 0, 0) }
    Check 'Explorer restarts at once: says so, exit 1' ($box -and $p.WaitForExit(5000) -and $p.ExitCode -eq 1) "exit=$($p.ExitCode)"
    }
}
finally {
    foreach ($x in $procs) { if (-not $x.HasExited) { $x.Kill(); $x.WaitForExit() } }
    Remove-Item $dir -Recurse -Force
}
"failed: $script:failed"; exit $script:failed
