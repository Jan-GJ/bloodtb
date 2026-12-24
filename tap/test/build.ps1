# Builds what app\test.ps1 -Part host needs, in $Dir: host.exe, a program with two XAML taskbars that
# stands in for Explorer, and $Prefix.dll, our DLL with its window and mutex names changed to match.
param([Parameter(Mandatory)][string]$Blood, [Parameter(Mandatory)][string]$Clang, [Parameter(Mandatory)][string]$Prefix, [Parameter(Mandatory)][string]$Dir)
$ErrorActionPreference = 'Stop'
$tap = Split-Path $PSScriptRoot
[void](New-Item -ItemType Directory -Force "$Dir\tap\src")
Copy-Item "$tap\build.ps1", "$tap\package.blood" "$Dir\tap"
$src = Get-Content "$tap\src\tap.blood" -Raw
foreach ($r in @('"BloodTB.App"', '.App'), @('"BloodTB.Tap"', '.Tap'), @('"BloodTB.Once"', '.Once'), @('"Shell_TrayWnd"', '.Tray'), @('"Shell_SecondaryTrayWnd"', '.Tray2')) {
    if (-not $src.Contains($r[0])) { throw "tap.blood has no $($r[0]) to rename" }
    $src = $src.Replace($r[0], "`"$Prefix$($r[1])`"")
}
Set-Content "$Dir\tap\src\tap.blood" $src -NoNewline
& "$Dir\tap\build.ps1" -Blood $Blood -Clang $Clang -Out "$Dir\$Prefix.dll"

$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest -property installationPath
$cl = "cl /nologo /std:c++17 /EHsc /O1 /W3 `"$PSScriptRoot\host.cpp`" /Fo`"$Dir\\`" /Fe`"$Dir\host.exe`" /link /MANIFEST:EMBED `"/MANIFESTINPUT:$PSScriptRoot\host.manifest`""
Set-Content "$Dir\host.cmd" "@call `"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul 2>nul`r`n@$cl"
$log = & $env:ComSpec /c "$Dir\host.cmd"
if ($LASTEXITCODE) { throw "the test host did not compile: $log" }
