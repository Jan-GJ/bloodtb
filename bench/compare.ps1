#Requires -Version 7.0
<#
.SYNOPSIS
  Prints a markdown table comparing two JSON files written by measure.ps1. The ratio is B / A.
.EXAMPLE
  .\compare.ps1 -A translucenttb.json -B rewrite.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$A,
    [Parameter(Mandatory)][string]$B
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture

$ja = Get-Content -LiteralPath $A -Raw | ConvertFrom-Json
$jb = Get-Content -LiteralPath $B -Raw | ConvertFrom-Json

function Get-Field($Object, [string]$Path) {
    foreach ($part in $Path.Split('.')) { $Object = $Object.$part }
    if ($null -eq $Object) { [double]::NaN } else { [double]$Object }
}
function Format-Value([double]$Value, [string]$Unit) {
    if ([double]::IsNaN($Value)) { return 'none' }
    switch ($Unit) {
        'KB' { '{0:N1} KB' -f ($Value / 1KB) }
        'MB' { '{0:N2} MB' -f ($Value / 1MB) }
        'ms' { '{0:N3} ms' -f $Value }
        '%'  { '{0:N4} %' -f $Value }
        '/s' { '{0:N2}' -f $Value }
        default { '{0:N0}' -f $Value }
    }
}
function Write-Row([string]$Label, [string]$Path, [string]$Unit = '') {
    $x = Get-Field $ja $Path; $y = Get-Field $jb $Path
    $ratio = if ([double]::IsNaN($x + $y)) { 'n/a' }
             elseif ($x -eq 0 -and $y -eq 0) { 'both 0' }
             elseif ($x -le 0 -or $y -lt 0) { 'n/a' }
             elseif ($y / $x -lt 0.01) { '{0:G2}' -f ($y / $x) }
             else { '{0:N2}' -f ($y / $x) }
    "| $Label | $(Format-Value $x $Unit) | $(Format-Value $y $Unit) | $ratio |"
}

"| | $($ja.name.Replace('|', '\|')) | $($jb.name.Replace('|', '\|')) | B / A |"
'|---|---:|---:|---:|'
Write-Row 'Shipped files, total' 'size.totalBytes' 'KB'
Write-Row 'Shipped files, count' 'size.fileCount'
Write-Row 'Exe alone' 'size.exeBytes' 'KB'
foreach ($side in 'target', 'explorer') {
    $p = if ($side -eq 'explorer') { 'explorer (noisy): ' } else { '' }
    Write-Row "${p}Private working set, median" "$side.memory.privateWorkingSet.median" 'MB'
    Write-Row "${p}Private working set, max" "$side.memory.privateWorkingSet.max" 'MB'
    Write-Row "${p}Working set, median" "$side.memory.workingSet.median" 'MB'
    Write-Row "${p}Private bytes, median" "$side.memory.privateBytes.median" 'MB'
    Write-Row "${p}Peak working set since start" "$side.memory.peakWorkingSet" 'MB'
    Write-Row "${p}Idle CPU cycles per second" "$side.idle.cyclesPerSecond"
    Write-Row "${p}Idle CPU cycles per second, median second" "$side.idle.cyclesPerSecondMedian"
    Write-Row "${p}Idle CPU cycles per second, seconds without input" "$side.idle.cyclesPerSecondNoInput"
    Write-Row "${p}Idle CPU, share of one core" "$side.idle.cpuPercentOfOneCore" '%'
    Write-Row "${p}Idle CPU time, whole phase (15.6 ms steps)" "$side.idle.cpuTimeMs" 'ms'
    Write-Row "${p}Idle context switches per second" "$side.idle.contextSwitchesPerSecond" '/s'
    Write-Row "${p}Active CPU cycles, whole phase" "$side.active.cycles"
    Write-Row "${p}Active CPU, from cycles" "$side.active.cpuMsFromCycles" 'ms'
    Write-Row "${p}Active CPU time (15.6 ms steps)" "$side.active.cpuTimeMs" 'ms'
    Write-Row "${p}Active cycles above idle, per window" "$side.active.cyclesAboveIdlePerWindow"
    Write-Row "${p}Handles, median" "$side.objects.handles.median"
    Write-Row "${p}GDI objects, median" "$side.objects.gdi.median"
    Write-Row "${p}USER objects, median" "$side.objects.user.median"
    Write-Row "${p}Threads, median" "$side.objects.threads.median"
    Write-Row "${p}Modules" "$side.objects.modules"
}

''
foreach ($pair in @('A', $ja), @('B', $jb)) {
    $j = $pair[1]
    "- $($pair[0]): $($j.name), version $($j.process.fileVersion), up $($j.process.uptimeSeconds) s, measured $('{0:yyyy-MM-dd HH:mm}' -f $j.measuredAt), idle phase $($j.target.idle.seconds) s"
    foreach ($w in $j.warnings) { "  - Warning: $w" }
}
if ([math]::Abs($ja.target.idle.seconds - $jb.target.idle.seconds) -gt 1) { '- The idle phases differ in length: compare only the per-second rows and shares, not whole-phase idle totals.' }
if ($ja.explorer.pid -ne $jb.explorer.pid) { '- explorer.exe was restarted between the two runs, so its rows are not comparable.' }
'- explorer rows are context only; run each measurement several times before reading anything into them.'
