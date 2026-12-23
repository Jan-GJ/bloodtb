# Tests loading and unloading the DLL without touching Explorer: in test\host.cpp, a program with two
# taskbars of its own. The DLL is a copy whose window and event names are changed to match.
#   -Keep  leaves the built files in that directory for other tests, and runs nothing
param([Parameter(Mandatory)][string]$Blood, [Parameter(Mandatory)][string]$Clang, [int]$Cycles = 200, [string]$Prefix = "BTBTest$PID", [string]$Keep)
$ErrorActionPreference = 'Stop'
$dir = $Keep ? $Keep : (Join-Path ([IO.Path]::GetTempPath()) "bloodtb-tap-$PID")
[void](New-Item -ItemType Directory -Force "$dir\tap\src")
try {
    Copy-Item "$PSScriptRoot\build.ps1", "$PSScriptRoot\package.blood" "$dir\tap"
    $src = Get-Content "$PSScriptRoot\src\tap.blood" -Raw
    foreach ($r in @('"BloodTB.App"', '.App'), @('"BloodTB.Tap"', '.Tap'), @('"BloodTB.Leave"', '.Leave'), @('"BloodTB.Gone"', '.Gone'), @('"Shell_TrayWnd"', '.Tray'), @('"Shell_SecondaryTrayWnd"', '.Tray2')) {
        if (-not $src.Contains($r[0])) { throw "tap.blood has no $($r[0]) to rename" }
        $src = $src.Replace($r[0], "`"$Prefix$($r[1])`"")
    }
    Set-Content "$dir\tap\src\tap.blood" $src -NoNewline
    & "$dir\tap\build.ps1" -Blood $Blood -Clang $Clang -Out "$dir\$Prefix.dll"

    $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest -property installationPath
    $cl = "cl /nologo /std:c++17 /EHsc /O1 /W3 `"$PSScriptRoot\test\host.cpp`" /Fo`"$dir\\`" /Fe`"$dir\host.exe`" /link /MANIFEST:EMBED `"/MANIFESTINPUT:$PSScriptRoot\test\host.manifest`""
    Set-Content "$dir\host.cmd" "@call `"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul 2>nul`r`n@$cl"
    & $env:ComSpec /c "$dir\host.cmd" | Write-Verbose
    if ($LASTEXITCODE) { throw 'the test host did not compile, see -Verbose' }
    if ($Keep) { return }

    $clock = [Diagnostics.Stopwatch]::StartNew()
    & "$dir\host.exe" $Prefix "$dir\$Prefix.dll" $Cycles
    "{0} {1} load and unload cycles in {2:n0} s, exit code 0x{3:X}" -f ($LASTEXITCODE ? 'FAIL' : 'PASS'), $Cycles, $clock.Elapsed.TotalSeconds, $LASTEXITCODE
    $failed = [int][bool]$LASTEXITCODE
}
finally { if (-not $Keep) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue } }
exit $failed
