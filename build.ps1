# Builds dist\bloodtb.exe and dist\bloodtb_tap.dll, and writes their hashes to dist\SHA256SUMS.
# -Blood and -Clang default to what is on PATH. lld-link.exe must sit beside clang.exe.
#
# To sign both files as well, give the thumbprint of a code-signing certificate you have, in the
# current user's store or on a token or card whose software shows it there. Nothing is signed without.
#   build.ps1 -Certificate 0123456789ABCDEF0123456789ABCDEF01234567
param(
    [string]$Blood = (Get-Command blood.exe -ErrorAction Stop).Source,
    [string]$Clang = (Get-Command clang.exe -ErrorAction Stop).Source,
    [ValidatePattern('^([0-9A-Fa-f]{40})?$')][string]$Certificate,
    [string]$TimestampUrl = 'http://timestamp.digicert.com'
)
$ErrorActionPreference = 'Stop'
function Find-SdkTool([string]$Name) {
    $found = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\$Name" | Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
    if (-not $found) { throw "$Name not found. It comes with the Windows SDK." }
    $found.FullName
}
$dist = (New-Item -ItemType Directory -Force "$PSScriptRoot\dist").FullName
$files = "$dist\bloodtb.exe", "$dist\bloodtb_tap.dll"

$rc = Find-SdkTool rc.exe
$res = "$dist\exe.res", "$dist\dll.res"
try {
    & $rc /nologo /fo $res[0] "$PSScriptRoot\bloodtb.rc"
    if ($LASTEXITCODE) { throw "rc failed ($LASTEXITCODE)" }
    & $rc /nologo /d DLL /fo $res[1] "$PSScriptRoot\bloodtb.rc"
    if ($LASTEXITCODE) { throw "rc failed ($LASTEXITCODE)" }
    & "$PSScriptRoot\app\build.ps1" -Blood $Blood -Clang $Clang -Out $files[0] -Res $res[0]
    & "$PSScriptRoot\tap\build.ps1" -Blood $Blood -Clang $Clang -Out $files[1] -Res $res[1]
}
finally { Remove-Item $res -ErrorAction SilentlyContinue }
foreach ($f in $files) {
    $v = (Get-Item $f).VersionInfo
    if ($v.ProductName -ne 'BloodTB') { throw "$f has no version information of ours" }
}

if ($Certificate) {
    $signtool = Find-SdkTool signtool.exe
    & $signtool sign /sha1 $Certificate /fd SHA256 /tr $TimestampUrl /td SHA256 /d BloodTB /du https://github.com/Jan-GJ/bloodtb $files
    if ($LASTEXITCODE) { throw "signing failed ($LASTEXITCODE)" }
    # /pa: the policy Windows applies to programs. /tw: a missing timestamp counts as a failure (2).
    & $signtool verify /pa /all /tw $files
    if ($LASTEXITCODE) { throw "the signature doesn't verify ($LASTEXITCODE)" }
}
else { 'Not signed: no -Certificate given.' }

$files | ForEach-Object { "$((Get-FileHash $_ -Algorithm SHA256).Hash.ToLower())  $(Split-Path $_ -Leaf)" } | Set-Content "$dist\SHA256SUMS"
Get-ChildItem $files | Format-Table Name, Length, @{ n = 'Version'; e = { $_.VersionInfo.FileVersion } }
