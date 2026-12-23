# Builds dist\bloodtb.exe and dist\bloodtb_tap.dll.
# Both parameters default to what is on PATH. lld-link.exe must sit beside clang.exe.
param(
    [string]$Blood = (Get-Command blood.exe -ErrorAction Stop).Source,
    [string]$Clang = (Get-Command clang.exe -ErrorAction Stop).Source
)
$ErrorActionPreference = 'Stop'
$dist = (New-Item -ItemType Directory -Force "$PSScriptRoot\dist").FullName
& "$PSScriptRoot\app\build.ps1" -Blood $Blood -Clang $Clang -Out "$dist\bloodtb.exe"

$saved = $env:BLOOD_CC, $env:PATH, $env:LINK
Push-Location "$PSScriptRoot\tap"
try {
    $env:BLOOD_CC = $Clang
    $env:PATH = "$(Split-Path $Clang);$env:PATH"
    $env:LINK = $null  # the exe's linker options would break a DLL
    & $Blood build bloodtb_tap --emit cdylib --opt z --lto full -o "$dist\bloodtb_tap.dll"
    if ($LASTEXITCODE) { throw "blood build failed ($LASTEXITCODE)" }
    Remove-Item "$dist\bloodtb_tap.lib" -ErrorAction SilentlyContinue
}
finally {
    Pop-Location
    $env:BLOOD_CC, $env:PATH, $env:LINK = $saved
}
Get-ChildItem $dist | Format-Table Name, Length
