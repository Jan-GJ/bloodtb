# BloodTB

Makes the Windows 11 taskbar fully transparent, on every monitor. No settings and no window: a tray icon, a drop of blood, whose menu has one item, **Quit**.

It is a tiny take on [TranslucentTB](https://github.com/TranslucentTB/TranslucentTB), written in [Blood](https://github.com/anomalyco/blood), a new systems language. There is no C or C++ in the program, only in one of its tests.

| | TranslucentTB 2026.4 | BloodTB |
|---|---|---|
| Files on disk | 3.75 MB | 0.15 MB |
| RAM (private working set) | 16.6 MB | 1.3 MB |
| Private bytes | 63.1 MB | 3.8 MB |
| CPU while the PC is in use | 0.68% of one core | 0% |

BloodTB's memory and CPU numbers are from version 0.1.0, which works the same way. Median of three runs on one PC (Ryzen 7 9800X3D, Windows 11 build 26300), measured with [`bench/measure.ps1`](bench/measure.ps1). TranslucentTB does far more: blur, acrylic, colours, and rules for maximised windows, Start and Task View. If you want any of that, use TranslucentTB.

> [!WARNING]
> This is an experiment. Blood is pre-alpha, the files are not signed, and the program loads a DLL into `explorer.exe`, as TranslucentTB does. A Windows update can break it. Antivirus or anti-cheat software may dislike an unsigned DLL in Explorer, so read [Anti-cheat](#anti-cheat) before you use it on a PC you play online games on.

## Install

You need 64-bit Windows 11, a CPU with AVX2, and the [Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe), which most PCs already have.

1. Close TranslucentTB and similar tools.
2. Download the zip from the [latest release](https://github.com/Jan-GJ/bloodtb/releases/latest) and extract it.
3. Open a terminal in that folder and run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File install.ps1
   ```

This copies the two files to `%LOCALAPPDATA%\Programs\BloodTB`, starts the program, and has it start with Windows. It needs no administrator rights. Add `-NoStartup` to leave out starting with Windows, or `-Uninstall` to remove everything.

To try it without installing, run `bloodtb.exe` with `bloodtb_tap.dll` beside it.

If you update from 0.2.0, `install.ps1` doesn't start the new version. Sign out or restart once. With any other version, Explorer keeps the earlier DLL loaded until then.

## Anti-cheat

**BloodTB doesn't react to anti-cheats. Its DLL stays in Explorer while you play**, as TranslucentTB's does. It never touches a game or an anti-cheat, only Explorer, and it doesn't hide: both files carry their name, version and this address, and nothing in them is packed or obfuscated.

On 24 December 2026 we found no report of an anti-cheat acting on TranslucentTB in its GitHub issues. That is a good sign, not a promise:

- No anti-cheat vendor has checked or approved BloodTB, and a ban is always their decision.
- TranslucentTB's files are signed and widely used. BloodTB's are neither.

If that risk is too much for you, don't run it on a PC you play on. Quit gives you the normal taskbar back, but the DLL stays loaded, idle, until you sign out or restart.

Version 0.2.0 took its DLL out of Explorer while an anti-cheat ran and put it back afterwards. **Don't use that version:** putting it back can crash Explorer, and did so twice in a day at the start of a game with BattlEye.

## Signature

The files are **not signed**, so Windows can't tell you who made them. The zip has a `SHA256SUMS` file. That lets you check that the files are complete, not who made them.

If you have a code-signing certificate, `build.ps1 -Certificate <thumbprint>` signs your own build and checks the result.

## Build it yourself

You need:

- **Visual Studio Build Tools** with the C++ desktop workload and a Windows 11 SDK
- **[LLVM](https://github.com/llvm/llvm-project/releases)** 16 or newer, for `clang.exe` and `lld-link.exe` (built with 21.1.8)
- **PowerShell 7** (`pwsh`)
- **Blood for Windows** (built with 0.0.21)

Blood's [releases](https://github.com/anomalyco/blood/releases) had no Windows version when this was written. If they still don't, there are two ways to get it:

- Take the archive that Blood's own CI builds. This needs the [GitHub CLI](https://cli.github.com), signed in. These are test builds, and GitHub deletes them after a week.

  ```powershell
  $run = gh api "repos/anomalyco/blood/actions/artifacts?name=blood-windows-x86_64-release&per_page=1" --jq ".artifacts[0].workflow_run.id"
  gh run download $run -R anomalyco/blood -n blood-windows-x86_64-release -D blood-download
  Expand-Archive blood-download\blood-*-windows-x86_64.zip blood
  ```

- Or [build Blood from source](https://github.com/anomalyco/blood/blob/HEAD/docs/windows-bootstrap.md).

Then:

```powershell
git clone https://github.com/Jan-GJ/bloodtb
cd bloodtb
pwsh -File build.ps1 -Blood C:\path\to\blood\bin\blood.exe -Clang "C:\Program Files\LLVM\bin\clang.exe"
pwsh -File install.ps1
```

Blood changes quickly and makes no compatibility promises yet, so a newer version may refuse this code.

`app\test.ps1` tests both files without touching Explorer. It takes `-Blood` and `-Clang` as above, and `-Part`:

- `tray` tests the icon and its menu, `attach` a taskbar without XAML.
- `host` tests both files together with a stand-in for Explorer.

## How it works

- **`app/`** is `bloodtb.exe`. It asks Explorer to load the DLL through XAML Diagnostics, the interface Visual Studio uses to inspect XAML apps, and then sleeps. It attaches again when Explorer restarts. If Explorer restarts within 30 seconds of that, it stops, so that a crash can't loop.
- **`tap/`** is `bloodtb_tap.dll`. XAML tells it about every element Explorer creates. It keeps the taskbar's `BackgroundFill` and `BackgroundStroke` rectangles and gives them a transparent brush. It also watches the exe's process and puts the original brushes back when that ends, even after a crash.

The DLL subscribes to XAML once for each Explorer process and then stays until that ends. Start BloodTB again and it wakes the DLL that is already there. Subscribing makes XAML walk the elements of every thread in Explorer, and it ends the process if it can't resolve one.

Windows 11 has no setting or public API that clears the taskbar, as of version 26H2, so a DLL in Explorer is the only way we know.

## Licence

[GPL-3.0](LICENSE). The way it finds and clears the taskbar comes from [TranslucentTB](https://github.com/TranslucentTB/TranslucentTB) by Charles Milette and contributors, which has the same licence.
