# Builds dist\bloodtb.exe. $Clang needs lld-link.exe beside it, plus the MSVC and Windows SDK
# libraries. $Res is a compiled resource file to put in.
param(
    [Parameter(Mandatory)][string]$Blood,
    [Parameter(Mandatory)][string]$Clang,
    [string]$Out = (Join-Path $PSScriptRoot '..\dist\bloodtb.exe'),
    [string]$Res
)
$ErrorActionPreference = 'Stop'
$saved = $env:BLOOD_CC, $env:PATH, $env:LINK
Push-Location $PSScriptRoot
try {
    $env:BLOOD_CC = $Clang
    $env:PATH = "$(Split-Path $Clang);$env:PATH"
    # package.blood may not pick a subsystem, so lld-link takes it from its own LINK variable.
    $env:LINK = '/SUBSYSTEM:WINDOWS /ENTRY:mainCRTStartup'
    # Blood adds its own version information and manifest. With this option the linker keeps the first, ours.
    if ($Res) { $env:LINK += " /FORCE:MULTIPLERES `"$Res`"" }
    & $Blood build bloodtb.main --release --opt z --lto full -o $Out
    if ($LASTEXITCODE) { throw "blood build failed ($LASTEXITCODE)" }
    # PE optional header: Subsystem 2 is GUI, 3 would open a console.
    $pe = [IO.File]::ReadAllBytes($Out)
    $subsystem = [BitConverter]::ToUInt16($pe, [BitConverter]::ToInt32($pe, 60) + 92)
    if ($subsystem -ne 2) { throw "$Out has subsystem $subsystem, not 2" }
    "$((Resolve-Path $Out).Path): $($pe.Length) bytes"
}
finally {
    Pop-Location
    $env:BLOOD_CC, $env:PATH, $env:LINK = $saved
}
