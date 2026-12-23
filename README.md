# BloodTB

Makes the Windows 11 taskbar fully transparent, on every monitor. No settings and no window: a tray icon whose menu has one item, **Quit**.

It is a tiny take on [TranslucentTB](https://github.com/TranslucentTB/TranslucentTB), written in [Blood](https://github.com/anomalyco/blood), a new systems language. There is no C or C++ in the program, only in one of its tests.

| | TranslucentTB 2026.4 | BloodTB |
|---|---|---|
| Files on disk | 3.75 MB | 0.13 MB |
| RAM (private working set) | 16.6 MB | 1.3 MB |
| Private bytes | 63.1 MB | 3.8 MB |
| CPU while the PC is in use | 0.68% of one core | 0% |

BloodTB's numbers are from version 0.1.0; a check of 0.2.0 at idle gave 1.2 MB of RAM and no measurable CPU time in a minute. Median of three runs on one PC (Ryzen 7 9800X3D, Windows 11 build 26300), measured with [`bench/measure.ps1`](bench/measure.ps1). TranslucentTB does far more: blur, acrylic, colours, and rules for maximised windows, Start and Task View. If you want any of that, use TranslucentTB.

> [!WARNING]
> This is an experiment. Blood is pre-alpha, the files are not signed, and the program loads a DLL into `explorer.exe`, as TranslucentTB does. A Windows update can break it. Antivirus or anti-cheat software may dislike an unsigned DLL in Explorer. BloodTB takes that DLL out while many protected games run, but read [Anti-cheat](#anti-cheat) before you use it on a PC you play online games on.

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

If you update from 0.1.0, Explorer keeps that version's DLL loaded until you sign out or restart. Do that before you start a protected game.

## Anti-cheat

Nobody can promise that a program is safe next to an anti-cheat, and this one doesn't. No anti-cheat vendor has checked or approved BloodTB, and a ban is always their decision. If that risk is too much for you, don't run it on a PC you play on.

What it does is stay out of the way, in the open. While one of these services runs, BloodTB puts the normal taskbar back and unloads its DLL from Explorer. When the last one stops, the taskbar turns clear again. If one already runs when BloodTB starts, it waits. The tray icon's tooltip says which one it is waiting for.

| Anti-cheat | Windows service |
|---|---|
| BattlEye | [`BEService`](https://www.battleye.com/support/faq/) |
| Easy Anti-Cheat | `EasyAntiCheat`, [`EasyAntiCheat_EOS`](https://feedback.vrchat.com/bug-reports/p/uninstalling-vrchat-doesnt-uninstall-eac-windows-10-11) |
| EA Javelin | [`EAAntiCheatService`](https://forums.ea.com/discussions/battlefield-6-technical-issues-en/ea-javelin-anticheat-service-not-starting/13828488) |
| FACEIT | [`FACEITService`](https://support.faceit.com/hc/en-us/articles/360014177880-The-service-cannot-be-started) |
| Riot Vanguard | [`vgc`](https://support.riotgames.com/en-us/riot/security/set-vgc-as-automatic) |
| Anti-Cheat Expert | [`AntiCheatExpert Service`](https://steamcommunity.com/app/2507950/discussions/0/4638240954399146668) |

Only `BEService`, `EasyAntiCheat` and `EasyAntiCheat_EOS` were seen on a real PC. The other names come from the linked pages.

What to know:

- **There is an overlap.** Windows reports the service as it starts, and the DLL is gone about a quarter of a second later. An open taskbar menu delays that until it closes. To be sure, quit BloodTB before you start the game.
- **Other anti-cheats are not noticed**, for example VAC, which has no service of its own, or those that only have a driver. Quit BloodTB yourself for those games.
- **Vanguard** can be set to start with Windows. Then `vgc` always runs and BloodTB stays off until you exit Vanguard. Its driver, `vgk`, loads at boot on most PCs and doesn't count here, so with Vanguard installed the two can run side by side while you don't play.
- **`bloodtb.exe` keeps running**, asleep, during the game. Only the DLL leaves.
- **It never touches a game or an anti-cheat.** It asks Windows whether those services run, and nothing else.
- **It doesn't hide.** Both files carry their name, version and this address, and nothing in them is packed or obfuscated.

The DLL unloads only when none of Explorer's threads can still be in it. If it can't be sure, it stays loaded but idle, because the alternative is a crash in Explorer.

One assumption is not documented by Microsoft: XAML loads the DLL and never gives that reference back, so BloodTB does it. That was tested on build 26300. If a later Windows version starts doing it itself, Explorer could crash and restart once when the DLL leaves. BloodTB then stops instead of trying again.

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

These tests don't touch Explorer. All of them take `-Blood` and `-Clang` as above:

- `app\test.ps1` tests the tray program.
- `app\test.ps1 -Part pause` tests both files together with a stand-in for Explorer. It starts and stops the Windows service `wcncsvc` in place of an anti-cheat.
- `tap\test.ps1` loads and unloads the DLL 200 times in that stand-in.

## How it works

- **`app/`** is `bloodtb.exe`. It asks Explorer to load the DLL through XAML Diagnostics, the interface Visual Studio uses to inspect XAML apps, and then sleeps. Windows' service manager wakes it when an anti-cheat starts or stops, so it doesn't poll. It attaches again when Explorer restarts. If Explorer restarts within 30 seconds of the DLL coming or going, it stops, so that a crash can't loop.
- **`tap/`** is `bloodtb_tap.dll`. XAML tells it about every element Explorer creates. It keeps the taskbar's `BackgroundFill` and `BackgroundStroke` rectangles and gives them a transparent brush. A thread of its own waits for the exe to end, even by a crash, or to send it away. Then it puts the original brushes back, unsubscribes while every thread XAML calls it on is stopped at its message loop, lets go of everything and unloads.

Windows 11 has no setting or public API that clears the taskbar, as of version 26H2, so a DLL in Explorer is the only way we know.

## Licence

[GPL-3.0](LICENSE). The way it finds and clears the taskbar comes from [TranslucentTB](https://github.com/TranslucentTB/TranslucentTB) by Charles Milette and contributors, which has the same licence.
