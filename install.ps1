# Installs BloodTB for the current user, starts it, and has it start with Windows.
#   install.ps1              install or update
#   install.ps1 -NoStartup   the same, without starting with Windows
#   install.ps1 -Uninstall   remove it again
param([switch]$NoStartup, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$files = 'bloodtb.exe', 'bloodtb_tap.dll'
$target = "$env:LOCALAPPDATA\Programs\BloodTB"
$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

# In a release zip the files are beside this script, after a build they are in dist.
$source = $PSScriptRoot, "$PSScriptRoot\dist" | Where-Object { Test-Path "$_\bloodtb.exe" } | Select-Object -First 1
if (-not $Uninstall -and -not $source) { throw 'bloodtb.exe not found. Run build.ps1 first, or use the release zip.' }

Get-Process bloodtb -ErrorAction SilentlyContinue | Stop-Process -PassThru | Wait-Process

# Explorer keeps the DLL open until it restarts, but an open file can still be renamed.
Get-ChildItem $target -Filter *.old -ErrorAction SilentlyContinue | Remove-Item -ErrorAction SilentlyContinue
foreach ($f in $files) {
    if (Test-Path "$target\$f") { Rename-Item "$target\$f" "$f.$(Get-Random).old" }
}
Get-ChildItem $target -Filter *.old -ErrorAction SilentlyContinue | Remove-Item -ErrorAction SilentlyContinue

if ($Uninstall) {
    Remove-ItemProperty $run BloodTB -ErrorAction SilentlyContinue
    Remove-Item $target -Recurse -ErrorAction SilentlyContinue
    'BloodTB is removed.'
    if (Test-Path $target) { "Explorer still has the DLL open. After you sign out or restart, delete $target" }
    return
}

[void](New-Item -ItemType Directory -Force $target)
foreach ($f in $files) { Copy-Item "$source\$f" $target; Unblock-File "$target\$f" }
if ($NoStartup) { Remove-ItemProperty $run BloodTB -ErrorAction SilentlyContinue }
else { Set-ItemProperty $run BloodTB "`"$target\bloodtb.exe`"" }
Start-Process "$target\bloodtb.exe"
"BloodTB is running from $target. To quit, right-click its tray icon."
