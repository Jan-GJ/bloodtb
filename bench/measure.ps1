#Requires -Version 7.0
<#
.SYNOPSIS
  Measures a running tray program, and the explorer.exe that owns the taskbar, for about a minute.

.DESCRIPTION
  Attaches read-only to a process that is already running. Never starts, stops, injects into or
  restarts anything. The only thing it creates is its own small test window in the active phase.

  Timeline: prepare -> settle 3 s -> idle phase (-Seconds) -> active phase (10 s of opening and
  closing a window 5x a second, plus 0.5 s for the target to finish its queue) -> report.

  Where the numbers come from:
    private working set  GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS_EX2.PrivateWorkingSetSize.
                         Same value as Task Manager's "Memory (private working set)" and WMI's
                         WorkingSetPrivate. WMI is not used: a query can take seconds and keeps
                         WmiPrvSE busy during the measurement.
    working set, peak    same call. The peak covers the whole process lifetime, not this window.
    private bytes        same call, PrivateUsage. Task Manager calls it "Commit size".
    CPU time             GetProcessTimes. Booked in ~15.6 ms ticks, so useless for an idle app.
    CPU cycles           QueryProcessCycleTime. Exact; this is the CPU number to compare.
                         "ms from cycles" divides it by the cycle counter rate, calibrated at start.
    context switches     NtQuerySystemInformation(SystemProcessInformation), summed per thread each
                         second. Switches of a thread that ends are lost for its last second.
    GDI / USER           GetGuiResources.  Handles: GetProcessHandleCount.
    modules              EnumProcessModulesEx, once, after the measured phases.

  Keeping the script out of the target's numbers: all of these calls are billed to the caller and
  none of them sends the target a message. Nothing is printed while measuring, because console
  output raises window events that a hooking target would react to.

.EXAMPLE
  $files = (Get-ChildItem 'C:\path\to\app' -Recurse -File).FullName
  .\measure.ps1 -Name rewrite -ProcessName MyTray -Files $files -OutJson .\rewrite.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$ProcessName,
    [Parameter(Mandatory)][string[]]$Files,
    [ValidateRange(3, 3600)][int]$Seconds = 45,
    [Parameter(Mandatory)][string]$OutJson
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture

$ActiveSeconds = 10
$ProcessName = $ProcessName -replace '\.exe$', ''
$warnings = [Collections.Generic.List[string]]::new()

# ---------------------------------------------------------------- native code
Add-Type -AssemblyName System.Windows.Forms
$references = @(
    'System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing.Primitives',
    'System.ComponentModel.Primitives', 'System.Collections', 'System.Runtime',
    'System.Runtime.InteropServices', 'System.Threading.Thread', 'Microsoft.Win32.Primitives',
    'System.Private.Windows.Core'      # only exists in newer .NET versions, which need it
) | Where-Object { Test-Path (Join-Path $PSHOME "$_.dll") }
Add-Type -ReferencedAssemblies $references -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace TrayBench {

// A normal top-level window that does not take focus. It deliberately has no WS_EX_NOACTIVATE or
// WS_EX_TOOLWINDOW: tools that watch windows skip those, which would hide their cost.
public class ProbeForm : Form {
    protected override bool ShowWithoutActivation { get { return true; } }
    public ProbeForm() {
        Text = "Benchmark window";
        StartPosition = FormStartPosition.Manual;
        var area = Screen.PrimaryScreen.WorkingArea;
        Size = new System.Drawing.Size(220, 90);
        Location = new System.Drawing.Point(area.Right - 240, area.Bottom - 110);
        MinimizeBox = MaximizeBox = false;
    }
}

public class Sample {
    public double T;                 // seconds since the start of the phase
    public long PrivateWS, WS, PrivateBytes, PeakWS;
    public ulong Cycles;
    public long Cpu100ns;
    public uint Handles, Gdi, User;
    public int Threads;
    public bool Input;               // mouse or keyboard was used since the previous sample
    public Dictionary<(long, long), uint> Switches = new Dictionary<(long, long), uint>();
}

public class Phase {
    public double Seconds;
    public List<Sample> Target = new List<Sample>(), Explorer = new List<Sample>();
    public int WindowsOpened, FocusTaken, InputSeconds, ForegroundChanges;
    public double SystemBusyPercent, ScriptCpuMs;
}

public static class Native {
    [StructLayout(LayoutKind.Sequential)]
    struct MemEx2 {
        public uint cb, PageFaultCount;
        public UIntPtr PeakWorkingSetSize, WorkingSetSize, QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage,
            QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage, PagefileUsage, PeakPagefileUsage,
            PrivateUsage, PrivateWorkingSetSize;
        public ulong SharedCommitUsage;
    }
    [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint cbSize, dwTime; }

    [DllImport("kernel32", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32")] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32", EntryPoint = "K32GetProcessMemoryInfo", SetLastError = true)]
    static extern bool GetProcessMemoryInfo(IntPtr h, ref MemEx2 m, uint cb);
    [DllImport("kernel32", SetLastError = true)] static extern bool GetProcessTimes(IntPtr h, out long c, out long e, out long k, out long u);
    [DllImport("kernel32", SetLastError = true)] static extern bool QueryProcessCycleTime(IntPtr h, out ulong cycles);
    [DllImport("kernel32")] static extern bool QueryThreadCycleTime(IntPtr h, out ulong cycles);
    [DllImport("kernel32")] static extern IntPtr GetCurrentThread();
    [DllImport("kernel32")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32", SetLastError = true)] static extern bool GetProcessHandleCount(IntPtr h, out uint n);
    [DllImport("kernel32")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    [DllImport("kernel32", EntryPoint = "K32EnumProcessModulesEx", SetLastError = true)]
    static extern bool EnumProcessModulesEx(IntPtr h, [Out] IntPtr[] mods, uint cb, out uint needed, uint filter);
    [DllImport("kernel32", EntryPoint = "K32GetModuleFileNameExW", CharSet = CharSet.Unicode)]
    static extern uint GetModuleFileNameEx(IntPtr h, IntPtr mod, StringBuilder name, uint size);
    [DllImport("user32")] static extern uint GetGuiResources(IntPtr h, uint flag);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out int pid);
    [DllImport("user32")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32")] static extern bool GetLastInputInfo(ref LastInput i);
    [DllImport("ntdll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int needed);

    static void Check(bool ok, string what) {
        if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error(), what + " failed: " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
    }

    public static IntPtr Open(int pid) {
        // QUERY_INFORMATION | VM_READ (module list only) | SYNCHRONIZE (to notice an exit)
        IntPtr h = OpenProcess(0x0400 | 0x0010 | 0x00100000, false, pid);
        Check(h != IntPtr.Zero, "OpenProcess(" + pid + ")");
        return h;
    }
    public static bool HasExited(IntPtr h) { return WaitForSingleObject(h, 0) == 0; }

    public static int TaskbarPid() {
        int pid = 0;
        IntPtr w = FindWindow("Shell_TrayWnd", null);
        if (w != IntPtr.Zero) GetWindowThreadProcessId(w, out pid);
        return pid;
    }

    public static string[] Modules(IntPtr h) {
        var mods = new IntPtr[4096]; uint need;
        Check(EnumProcessModulesEx(h, mods, (uint)(mods.Length * IntPtr.Size), out need, 3), "EnumProcessModulesEx");
        var list = new List<string>();
        for (int i = 0; i < Math.Min(mods.Length, (int)need / IntPtr.Size); i++) {
            var sb = new StringBuilder(1024);
            GetModuleFileNameEx(h, mods[i], sb, 1024);
            list.Add(sb.ToString());
        }
        return list.ToArray();
    }

    // Cycle counter rate: best of ten short spins (a preempted spin reads low).
    public static double CyclesPerMs() {
        double best = 0;
        for (int i = 0; i < 10; i++) {
            ulong a, b; var sw = Stopwatch.StartNew();
            QueryThreadCycleTime(GetCurrentThread(), out a);
            while (sw.Elapsed.TotalMilliseconds < 20) { }
            QueryThreadCycleTime(GetCurrentThread(), out b);
            best = Math.Max(best, (b - a) / sw.Elapsed.TotalMilliseconds);
        }
        return best;
    }

    static IntPtr buf = IntPtr.Zero; static int bufLen = 0;

    static Sample Read(IntPtr h, double t) {
        var s = new Sample { T = t };
        var m = new MemEx2(); m.cb = (uint)Marshal.SizeOf<MemEx2>();
        Check(GetProcessMemoryInfo(h, ref m, m.cb), "GetProcessMemoryInfo");
        s.PrivateWS = (long)m.PrivateWorkingSetSize; s.WS = (long)m.WorkingSetSize;
        s.PrivateBytes = (long)m.PrivateUsage; s.PeakWS = (long)m.PeakWorkingSetSize;
        long c, e, k, u; Check(GetProcessTimes(h, out c, out e, out k, out u), "GetProcessTimes"); s.Cpu100ns = k + u;
        Check(QueryProcessCycleTime(h, out s.Cycles), "QueryProcessCycleTime");
        Check(GetProcessHandleCount(h, out s.Handles), "GetProcessHandleCount");
        s.Gdi = GetGuiResources(h, 0); s.User = GetGuiResources(h, 1);
        return s;
    }

    // Fills in the thread data of both processes from one system snapshot (x64 struct offsets).
    static void ReadThreads(int pidA, Sample a, int pidB, Sample b) {
        int need, st;
        while ((st = NtQuerySystemInformation(5, buf, bufLen, out need)) == unchecked((int)0xC0000004)) {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
            bufLen = need + 262144; buf = Marshal.AllocHGlobal(bufLen);
        }
        if (st != 0) throw new Exception("NtQuerySystemInformation failed: 0x" + st.ToString("X8"));
        for (IntPtr p = buf; ; ) {
            long pid = Marshal.ReadInt64(p, 80);
            Sample s = pid == pidA ? a : pid == pidB ? b : null;
            if (s != null) {
                s.Threads = Marshal.ReadInt32(p, 4);
                for (int i = 0; i < s.Threads; i++) {
                    IntPtr th = p + 256 + i * 80;
                    // thread id + creation time, so that a reused id is not mistaken for the same thread
                    s.Switches[(Marshal.ReadInt64(th, 48), Marshal.ReadInt64(th, 16))] = (uint)Marshal.ReadInt32(th, 64);
                }
            }
            int next = Marshal.ReadInt32(p); if (next == 0) break; p += next;
        }
    }

    public static void WarmUp() {      // JIT everything and open the window once before measuring
        IntPtr self = GetCurrentProcess();
        var s = Read(self, 0); ReadThreads(Environment.ProcessId, s, -1, null);
        using (var f = new ProbeForm()) { f.Show(); Application.DoEvents(); f.Close(); }
        Application.DoEvents();
    }

    public static Phase Run(IntPtr hT, int pidT, IntPtr hE, int pidE, double seconds, bool churn, double drain) {
        var ph = new Phase(); var sw = Stopwatch.StartNew();
        long i0, k0, u0, i1, k1, u1, c, e, sk0, su0, sk1, su1;
        GetSystemTimes(out i0, out k0, out u0);
        GetProcessTimes(GetCurrentProcess(), out c, out e, out sk0, out su0);
        var li = new LastInput(); li.cbSize = 8; GetLastInputInfo(ref li);
        uint lastInput = li.dwTime; IntPtr fg = GetForegroundWindow();

        Action take = () => {
            double t = sw.Elapsed.TotalSeconds;
            var a = Read(hT, t); var b = Read(hE, t);
            ReadThreads(pidT, a, pidE, b);
            ph.Target.Add(a); ph.Explorer.Add(b);
            GetLastInputInfo(ref li);
            if (li.dwTime != lastInput) { ph.InputSeconds++; a.Input = b.Input = true; lastInput = li.dwTime; }
            IntPtr now = GetForegroundWindow();
            if (now != fg) { ph.ForegroundChanges++; fg = now; }
        };

        take();
        double end = seconds + drain, nextSample = 1, nextToggle = 0;
        ProbeForm form = null;
        while (true) {
            double t = sw.Elapsed.TotalSeconds;
            if (t >= end) break;
            if (HasExited(hT)) throw new Exception("The target process exited during the measurement.");
            if (HasExited(hE)) throw new Exception("explorer.exe exited during the measurement.");
            if (churn && t >= nextToggle) {
                if (form == null && t < seconds) {
                    form = new ProbeForm(); form.Show(); ph.WindowsOpened++;
                    if (GetForegroundWindow() == form.Handle) ph.FocusTaken++;
                } else if (form != null) { form.Close(); form.Dispose(); form = null; }
                nextToggle += 0.1;
            }
            if (t >= nextSample && nextSample < end - 0.25) { take(); nextSample += 1; }
            if (churn) { Application.DoEvents(); Thread.Sleep(5); }
            else Thread.Sleep(Math.Max(1, (int)((Math.Min(nextSample, end) - sw.Elapsed.TotalSeconds) * 1000)));
        }
        if (form != null) { form.Close(); form.Dispose(); Application.DoEvents(); }
        take();
        ph.Seconds = ph.Target[ph.Target.Count - 1].T - ph.Target[0].T;

        GetSystemTimes(out i1, out k1, out u1);   // kernel time includes idle time
        double total = (k1 - k0) + (u1 - u0);
        ph.SystemBusyPercent = total > 0 ? 100.0 * (total - (i1 - i0)) / total : 0;
        GetProcessTimes(GetCurrentProcess(), out c, out e, out sk1, out su1);
        ph.ScriptCpuMs = ((sk1 - sk0) + (su1 - su0)) / 10000.0;
        return ph;
    }
}
}
'@

# ---------------------------------------------------------------- helpers
function Get-Stat([double[]]$Values) {
    $s = @($Values | Sort-Object)
    $mid = [math]::Floor($s.Count / 2)
    $median = if ($s.Count % 2) { $s[$mid] } else { ($s[$mid - 1] + $s[$mid]) / 2 }
    [ordered]@{ median = [math]::Round($median); max = [math]::Round($s[-1]) }
}

function Get-CpuSummary($Samples, [double]$Duration, [double]$CyclesPerMs) {
    $first = $Samples[0]; $last = $Samples[$Samples.Count - 1]
    $cycles = [double]($last.Cycles - $first.Cycles)
    $perSecond = [Collections.Generic.List[double]]::new()
    $noInputCycles = 0.0; $noInputSeconds = 0.0; $noInputCount = 0
    [long]$switches = 0; $started = 0; $ended = 0; $quiet = 0
    for ($i = 1; $i -lt $Samples.Count; $i++) {
        $a = $Samples[$i - 1]; $b = $Samples[$i]
        $d = [double]($b.Cycles - $a.Cycles)
        if ($d -eq 0) { $quiet++ }
        $perSecond.Add($d / ($b.T - $a.T))
        if (-not $b.Input) { $noInputCycles += $d; $noInputSeconds += $b.T - $a.T; $noInputCount++ }
        foreach ($k in $b.Switches.Keys) {
            [uint32]$old = 0
            if ($a.Switches.TryGetValue($k, [ref]$old)) {
                $delta = [long]$b.Switches[$k] - $old
                if ($delta -lt 0) { $delta += 4294967296 }   # 32-bit counter wrapped
                $switches += $delta
            } else { $started++; $switches += $b.Switches[$k] }
        }
        foreach ($k in $a.Switches.Keys) { if (-not $b.Switches.ContainsKey($k)) { $ended++ } }
    }
    [ordered]@{
        seconds                = [math]::Round($Duration, 3)
        cpuTimeMs              = [math]::Round(($last.Cpu100ns - $first.Cpu100ns) / 10000, 3)
        cycles                 = $cycles
        cpuMsFromCycles        = [math]::Round($cycles / $CyclesPerMs, 3)
        cpuPercentOfOneCore    = [math]::Round(100 * $cycles / $CyclesPerMs / ($Duration * 1000), 4)
        cyclesPerSecond        = [math]::Round($cycles / $Duration)
        cyclesPerSecondMedian  = (Get-Stat $perSecond).median
        cyclesPerSecondMax     = (Get-Stat $perSecond).max
        # only the seconds in which nobody touched mouse or keyboard; null if there were none
        cyclesPerSecondNoInput = if ($noInputCount) { [math]::Round($noInputCycles / $noInputSeconds) } else { $null }
        intervalsNoInput       = $noInputCount
        intervalsWithoutCycles = $quiet
        intervals              = $Samples.Count - 1
        contextSwitches        = $switches
        contextSwitchesPerSecond = [math]::Round($switches / $Duration, 2)
        threadsStarted         = $started
        threadsEnded           = $ended
    }
}

function Get-MemorySummary($Samples) {
    [ordered]@{
        privateWorkingSet = Get-Stat $Samples.PrivateWS
        workingSet        = Get-Stat $Samples.WS
        privateBytes      = Get-Stat $Samples.PrivateBytes
        peakWorkingSet    = [long]$Samples[$Samples.Count - 1].PeakWS
    }
}

function Get-ProcessSummary($Idle, $Active, [string]$Side, [double]$CyclesPerMs, [int]$ModuleCount) {
    $i = $Idle.$Side; $a = $Active.$Side
    [ordered]@{
        memory       = Get-MemorySummary $i
        memoryActive = Get-MemorySummary $a
        idle         = Get-CpuSummary $i $Idle.Seconds $CyclesPerMs
        active       = Get-CpuSummary $a $Active.Seconds $CyclesPerMs
        objects      = [ordered]@{
            handles = Get-Stat $i.Handles
            gdi     = Get-Stat $i.Gdi
            user    = Get-Stat $i.User
            threads = Get-Stat $i.Threads
            modules = $ModuleCount
        }
    }
}

# ---------------------------------------------------------------- find the two processes
$session = (Get-Process -Id $PID).SessionId
$found = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Where-Object SessionId -EQ $session)
if ($found.Count -eq 0) { throw "No process named '$ProcessName' is running in this session. This script only attaches; start the program first." }
if ($found.Count -gt 1) { throw "$($found.Count) processes are named '$ProcessName' (pids $($found.Id -join ', ')). Exactly one is needed." }
$target = $found[0]
$image = $target.Path
$uptime = ((Get-Date) - $target.StartTime).TotalSeconds
if ($uptime -lt 60) { $warnings.Add("The target started only $([math]::Round($uptime)) s ago; start-up work may still be in the numbers.") }

$explorerPid = [TrayBench.Native]::TaskbarPid()
if (-not $explorerPid) { throw 'Shell_TrayWnd was not found; no taskbar is running.' }
$explorer = Get-Process -Id $explorerPid
if ($explorer.ProcessName -ne 'explorer') { throw "Shell_TrayWnd belongs to '$($explorer.ProcessName)', not to explorer." }
if ($explorerPid -eq $target.Id) { throw 'The target is the taskbar explorer.exe itself.' }

# ---------------------------------------------------------------- files
$fileItems = @($Files | ForEach-Object { Get-Item -LiteralPath $_ -Force })
$folder = $fileItems | Where-Object PSIsContainer | Select-Object -First 1
if ($folder) { throw "-Files takes files, not folders: $($folder.FullName)" }
$fileItems = @($fileItems | Sort-Object FullName -Unique)
$shippedExe = $fileItems | Where-Object Name -EQ "$ProcessName.exe" | Select-Object -First 1
if ($fileItems.FullName -notcontains $image) {
    $warnings.Add("The running image is not among -Files, so size and runtime numbers may describe different builds. Running: $image")
}

# ---------------------------------------------------------------- measure
$hT = [IntPtr]::Zero; $hE = [IntPtr]::Zero
try {
    try { $hT = [TrayBench.Native]::Open($target.Id) }
    catch { throw "Cannot open '$ProcessName' for reading. If it runs elevated, run this script elevated too. $($_.Exception.InnerException.Message)" }
    $hE = [TrayBench.Native]::Open($explorerPid)

    Write-Host "Measuring $ProcessName (pid $($target.Id)) and explorer (pid $explorerPid): $Seconds s idle, then $ActiveSeconds s with a small window blinking bottom right. Please leave mouse and keyboard alone."
    $cyclesPerMs = [TrayBench.Native]::CyclesPerMs()
    [TrayBench.Native]::WarmUp()
    [GC]::Collect()
    Start-Sleep -Seconds 3      # let the events from start-up and from the line above die down

    $startedAt = Get-Date
    $idle = [TrayBench.Native]::Run($hT, $target.Id, $hE, $explorerPid, $Seconds, $false, 0)
    $active = [TrayBench.Native]::Run($hT, $target.Id, $hE, $explorerPid, $ActiveSeconds, $true, 0.5)

    $modT = [TrayBench.Native]::Modules($hT)
    $modE = [TrayBench.Native]::Modules($hE)
}
finally {
    foreach ($h in $hT, $hE) { if ($h -ne [IntPtr]::Zero) { [void][TrayBench.Native]::CloseHandle($h) } }
}

# ---------------------------------------------------------------- judge the run
if ($idle.InputSeconds -gt 0) { $warnings.Add("Mouse or keyboard was used in $($idle.InputSeconds) of $Seconds idle seconds; idle CPU is not a clean idle. Compare the no-input figures, or rerun.") }
if ($idle.ForegroundChanges -gt 0) { $warnings.Add("The foreground window changed $($idle.ForegroundChanges)x in the idle phase.") }
if ($active.InputSeconds -gt 0) { $warnings.Add("Mouse or keyboard was used in $($active.InputSeconds) seconds of the active phase.") }
if ($active.FocusTaken -gt 0) { $warnings.Add("The test window took focus $($active.FocusTaken)x.") }
if ($idle.SystemBusyPercent -gt 15) { $warnings.Add("The whole system was $([math]::Round($idle.SystemBusyPercent)) % busy in the idle phase.") }
if ([TrayBench.Native]::TaskbarPid() -ne $explorerPid) { $warnings.Add('The taskbar moved to another process during the run.') }

$t = Get-ProcessSummary $idle $active 'Target' $cyclesPerMs $modT.Count
$e = Get-ProcessSummary $idle $active 'Explorer' $cyclesPerMs $modE.Count
foreach ($p in $t, $e) {
    # From the no-input seconds of both phases only: mouse movement can cost a hooking tool far more
    # than the windows do and would swamp this number. Null if either phase has no such second.
    $p.active.cyclesAboveIdlePerWindow = if ($p.idle.intervalsNoInput -and $p.active.intervalsNoInput) {
        [math]::Round(($p.active.cyclesPerSecondNoInput - $p.idle.cyclesPerSecondNoInput) * $p.active.seconds / $active.WindowsOpened)
    } else { $null }
}

$windir = $env:windir + '\'
$shippedNames = @($fileItems | Where-Object Extension -In '.dll', '.exe' | ForEach-Object Name)
$result = [ordered]@{
    schema      = 1
    name        = $Name
    measuredAt  = $startedAt.ToString('o')
    machine     = [ordered]@{
        osVersion = [Environment]::OSVersion.Version.ToString(); logicalProcessors = [Environment]::ProcessorCount
        cyclesPerMs = [math]::Round($cyclesPerMs)
    }
    process     = [ordered]@{
        name = $ProcessName; pid = $target.Id; image = $image
        fileVersion = $target.MainModule.FileVersionInfo.FileVersion
        startedAt = $target.StartTime.ToString('o'); uptimeSeconds = [math]::Round($uptime)
    }
    size        = [ordered]@{
        totalBytes = [long]($fileItems | Measure-Object Length -Sum).Sum
        exeBytes   = if ($shippedExe) { $shippedExe.Length } else { (Get-Item -LiteralPath $image).Length }
        exePath    = if ($shippedExe) { $shippedExe.FullName } else { $image }
        fileCount  = $fileItems.Count
        files      = @($fileItems | Sort-Object Length -Descending | ForEach-Object { [ordered]@{ path = $_.FullName; bytes = $_.Length } })
    }
    target      = $t
    explorer    = [ordered]@{
        noisy = $true
        note  = 'Context only. explorer.exe also runs the desktop, tray, file windows and shell extensions, and the active phase makes it add and remove a taskbar button. Differences between runs are not proof of an effect of the target.'
        pid   = $explorerPid
        uptimeSeconds = [math]::Round(((Get-Date) - $explorer.StartTime).TotalSeconds)
        shippedModulesLoaded = @($modE | Where-Object { (Split-Path $_ -Leaf) -in $shippedNames })
    } + $e
    targetModulesOutsideWindows = @($modT | Where-Object { -not $_.StartsWith($windir, 'OrdinalIgnoreCase') })
    activePhase = [ordered]@{ windowsOpened = $active.WindowsOpened; focusTaken = $active.FocusTaken }
    environment = [ordered]@{
        idleInputSeconds = $idle.InputSeconds; idleForegroundChanges = $idle.ForegroundChanges
        activeInputSeconds = $active.InputSeconds; activeForegroundChanges = $active.ForegroundChanges
        systemBusyPercentIdle = [math]::Round($idle.SystemBusyPercent, 1); systemBusyPercentActive = [math]::Round($active.SystemBusyPercent, 1)
        scriptCpuMsIdle = $idle.ScriptCpuMs; scriptCpuMsActive = $active.ScriptCpuMs
    }
    warnings    = @($warnings)
}

$outPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutJson)
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outPath))
$result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $outPath -Encoding utf8

# ---------------------------------------------------------------- table
function MB($Bytes) { '{0:N1} MB' -f ($Bytes / 1MB) }
function MedMax($Stat, [switch]$Bytes) {
    if ($Bytes) { "$(MB $Stat.median) / $(MB $Stat.max)" } else { '{0:N0} / {1:N0}' -f $Stat.median, $Stat.max }
}
function NoInput($Cpu) { if ($Cpu.intervalsNoInput) { '{0:N0} ({1} s)' -f $Cpu.cyclesPerSecondNoInput, $Cpu.intervalsNoInput } else { 'no such second' } }
function PerWindow($Cpu) { if ($null -eq $Cpu.cyclesAboveIdlePerWindow) { 'needs no-input seconds' } else { '{0:N0}' -f $Cpu.cyclesAboveIdlePerWindow } }
function Row($Label, $A, $B = '') { '{0,-38}{1,24}{2,26}' -f $Label, $A, $B }
''
"$Name   ($image, version $($result.process.fileVersion))"
Row 'Shipped files' ('{0:N0} B in {1}' -f $result.size.totalBytes, $result.size.fileCount)
Row 'Exe alone' ('{0:N0} B' -f $result.size.exeBytes)
''
Row '' $ProcessName 'explorer (noisy, context)'
Row 'Private working set, median / max' (MedMax $t.memory.privateWorkingSet -Bytes) (MedMax $e.memory.privateWorkingSet -Bytes)
Row 'Working set, median / max' (MedMax $t.memory.workingSet -Bytes) (MedMax $e.memory.workingSet -Bytes)
Row 'Private bytes, median / max' (MedMax $t.memory.privateBytes -Bytes) (MedMax $e.memory.privateBytes -Bytes)
Row 'Peak working set since start' (MB $t.memory.peakWorkingSet) (MB $e.memory.peakWorkingSet)
Row 'Handles, median / max' (MedMax $t.objects.handles) (MedMax $e.objects.handles)
Row 'GDI objects, median / max' (MedMax $t.objects.gdi) (MedMax $e.objects.gdi)
Row 'USER objects, median / max' (MedMax $t.objects.user) (MedMax $e.objects.user)
Row 'Threads, median / max' (MedMax $t.objects.threads) (MedMax $e.objects.threads)
Row 'Modules' $t.objects.modules $e.objects.modules
foreach ($phase in 'idle', 'active') {
    $x = $t.$phase; $y = $e.$phase
    ''
    if ($phase -eq 'idle') { "Idle, $($x.seconds) s" } else { "Active, $($x.seconds) s, $($active.WindowsOpened) windows opened and closed" }
    Row '  CPU time (15.6 ms steps)' ('{0:N1} ms' -f $x.cpuTimeMs) ('{0:N1} ms' -f $y.cpuTimeMs)
    Row '  CPU cycles' ('{0:N0}' -f $x.cycles) ('{0:N0}' -f $y.cycles)
    Row '  = ms of CPU, from cycles' ('{0:N3} ms' -f $x.cpuMsFromCycles) ('{0:N3} ms' -f $y.cpuMsFromCycles)
    Row '  = share of one core' ('{0:N4} %' -f $x.cpuPercentOfOneCore) ('{0:N4} %' -f $y.cpuPercentOfOneCore)
    Row '  Cycles per second, no-input seconds' (NoInput $x) (NoInput $y)
    Row '  Context switches' ('{0:N0}' -f $x.contextSwitches) ('{0:N0}' -f $y.contextSwitches)
    if ($phase -eq 'active') { Row '  Cycles above idle, per window' (PerWindow $x) (PerWindow $y) }
}
''
"Shipped modules loaded in explorer: $(if ($result.explorer.shippedModulesLoaded) { ($result.explorer.shippedModulesLoaded | Split-Path -Leaf) -join ', ' } else { 'none' })"
foreach ($w in $warnings) { "WARNING: $w" }
"JSON: $outPath"
