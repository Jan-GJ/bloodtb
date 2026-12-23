# Builds dist\bloodtb_tap.dll. $Clang needs lld-link.exe beside it, plus the MSVC and Windows SDK
# libraries. $Res is a compiled resource file to put in.
param(
    [Parameter(Mandatory)][string]$Blood,
    [Parameter(Mandatory)][string]$Clang,
    [string]$Out = (Join-Path $PSScriptRoot '..\dist\bloodtb_tap.dll'),
    [string]$Res
)
$ErrorActionPreference = 'Stop'
$saved = $env:BLOOD_CC, $env:PATH, $env:LINK
Push-Location $PSScriptRoot
try {
    $env:BLOOD_CC = $Clang
    $env:PATH = "$(Split-Path $Clang);$env:PATH"
    # Blood adds its own version information. With this option the linker keeps the first, ours.
    $env:LINK = if ($Res) { "/FORCE:MULTIPLERES `"$Res`"" }
    & $Blood build bloodtb_tap --emit cdylib --opt z --lto full -o $Out
    if ($LASTEXITCODE) { throw "blood build failed ($LASTEXITCODE)" }
    Remove-Item ([IO.Path]::ChangeExtension($Out, 'lib')) -ErrorAction SilentlyContinue
    "$((Resolve-Path $Out).Path): $((Get-Item $Out).Length) bytes"
}
finally {
    Pop-Location
    $env:BLOOD_CC, $env:PATH, $env:LINK = $saved
}
