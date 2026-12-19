# Running the ESRO client on a real Windows machine

Written 2026-12-19, after the VM finding. This is what the client needs, what the probe
script does to the machine, and how to launch it without GitHub Actions.

## Why this exists

On a GitHub Actions runner, which is a Hyper-V virtual machine, every session is killed by
the server a short time after the character enters the world. Run #106 measured it exactly:
the world appeared at 19:35:30.6Z, the server sent a TCP FIN at 19:35:47.5Z, the client
answered RST, and the client's box "You have been disconnected from the server" appeared at
19:35:52.9Z. No game-level message from the server precedes the close; the server simply ends
the connection. The client window's class name is `MaxiGuard` and `MaxiGuard.dll` (18.9 MB) is
loaded into the client process, so the client ships an anti-cheat that is known to react to
virtual machines.

The user's own PC, same account, same client, stays connected for a day or more. That is the
proof that the environment is the problem, not the bot.

## The machine

- Windows 10 or 11, 64-bit. The runner image was Windows Server 2022 (`10.0.26100`), so either
  is known to run the client.
- About 10 GB free for the client, plus room for evidence screenshots.
- A real GPU or at least working Direct3D 9; the client is a 3D game and the runner fell back
  to software rendering.
- **An unlocked, logged-in desktop session.** The probe drives the game with `SendInput` and
  reads it with `PrintWindow`, and it calls `SetForegroundWindow` before every key. If the
  screen locks, or the session is disconnected, input goes nowhere and the run is wasted.
  Disable sleep and the lock screen for the duration.
- **Administrator rights** for the first run: DEP settings, an HKLM registry key, and the
  runtime install all need elevation.

## Where the client lives

The probe defaults to `D:\esro\client` and expects `SRO_Client_VTX.exe` there. It also accepts
any folder: set `ESRO_CLIENT_ROOT` (the local runner does this for you) or pass `-ClientRoot`.

The folder must contain at least:

| file | size seen | role |
| --- | --- | --- |
| `Silkroad.exe` | 2,408,448 | the launcher; patches the client, then starts `SRO_Client_VTX.exe` |
| `SRO_Client_VTX.exe` | 11,489,280 | the game client |
| `MaxiGuard.dll` | 18,916,864 | the anti-cheat, loaded into the client process |
| `Vortex.dll` | 806,912 | client addon loader |
| `Replacer.exe` | 2,289,664 | the launcher's patcher |
| `MacroAutoLogin.exe` | 65,024 | the server's own auto-login helper; the probe starts it once, inspects it, then kills it and logs in by hand |
| `GFXFileManager.dll`, `srwb.dll`, `WebView2Loader.dll`, `d3dx9.dll`, `d3dx9_43.dll` | | graphics, browser and DirectX shims |
| `Data.pk2` | 5,097,824,256 | game data |
| `Map.pk2` | 1,346,527,232 | maps |
| `Media.pk2` | 1,221,267,456 | media |
| `Music.pk2` | 81,432,576 | music |
| `Particles.pk2` | 223,399,936 | particles |
| `setting\` | | client settings, written by the client itself |

The client archive the runner downloads is
`https://drive.usercontent.google.com/download?id=1hFX17AII5RwE6RIm-w74L9GuSMYAwCKS&export=download&confirm=t`
(2,520,682,466 bytes). If the machine already has ESRO installed from the launcher, that
install is enough; nothing has to be downloaded again.

## What the first run changes on the machine

The probe does this every run; it is idempotent.

1. **Runtimes** — if `C:\Windows\SysWOW64\msvcr100.dll` is missing it installs the Visual C++
   redistributables and DirectX 9 through Chocolatey (`choco install vcredist-all directx`).
   If Chocolatey is not installed, install the two runtimes by hand instead.
2. **DEP** — `Set-ProcessMitigation -Disable Dep` for `sro_client.exe`, `silkroad.exe` and
   `replacer.exe`. The client will not run with DEP on.
3. **Registry** — writes `InstallPath` under both `HKLM:\SOFTWARE\SilkroadOnline` and
   `HKLM:\SOFTWARE\WOW6432Node\SilkroadOnline`, pointing at the client folder.
4. **Compatibility** — sets `HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers`
   for `SRO_Client_VTX.exe` to `~ WIN7RTM`.
5. **Process cleanup** — kills any leftover `SRO_Client_VTX`, `Silkroad`, `MacroAutoLogin` and
   `replacer` processes and refuses to start if a gateway connection is still held.

Nothing is installed into the client folder except what the launcher itself patches.

## Credentials

The probe reads three environment variables: `ESRO_USER`, `ESRO_PASS`, `ESRO_PIN`, plus
`MANUAL_LOGIN=1`. The GitHub workflow supplied them from repository secrets. Locally,
`run_local.ps1` reads them from `local.env` in the repository root, three lines:

```
ESRO_USER=capo080
ESRO_PASS=...
ESRO_PIN=....
```

Keep that file out of git. The PIN is not typed: the client shows a keypad and the probe clicks
the digit buttons, checking after each press that the digit registered.

## Launching it

From an elevated PowerShell, in the repository root:

```
powershell -ExecutionPolicy Bypass -File scripts\run_local.ps1 -ClientRoot "D:\esro\client"
```

The wrapper checks for admin, loads `local.env`, points the probe at the local `docs` folder,
and runs a copy of `scripts\probe_esro.ps1` with its git push disabled. Everything the probe
writes lands in `docs\` on that machine: screenshots, `transcript.txt`, packet dumps.

## What the probe does, in order

1. Resolves the client folder and inventories it.
2. Checks the runtimes, DEP, registry and compatibility settings.
3. Starts the launcher, waits for it to finish patching (no `Replacer.exe` and no writes for
   20 seconds), then starts the client, retrying up to three times.
4. Types the account name and password into the login form.
5. Opens the PIN dialog and clicks the four digits.
6. Leaves character creation, selects the character, presses Start.
7. Photographs the world, reads the bag and the gold, idles 60 seconds with the disconnect box
   polled every 250 ms.
8. Reads the Auto-Potion thresholds **without changing them** (the user's rule: the bot works
   from whatever the character is already set to), then cancels the dialog.
9. Turns Auto-Hunt on, watches for five minutes with a capture every 30 seconds.
10. Closes the client with WM_CLOSE and settles 20 seconds, so the session ends closed rather
    than abandoned.

## Known state of the bot

Proven on the runner: unattended login with the PIN, world entry, the macro panel, Auto-Hunt,
kills, levels, and item loot (bag points 110 to 139, a robe picked up automatically).

Not proven yet: gold loot (the gold readings move in both directions with nothing bought or
sold), movement, and Auto Store, which needs an NPC in town and therefore needs movement.

The Auto-Potion readback has not run to completion yet: every run so far died before reaching
that stage.

## Caveats worth knowing before picking the machine

- One account, one session: while the bot is running, nobody can play on that account. The
  server refuses a second login with "the account is already open".
- The client must be the foreground window. Do not use the machine while a run is going.
- Each session currently ends with a server-side close on a VM; on real hardware it should not,
  but that is exactly what the first run on real hardware is for: it is the test.
