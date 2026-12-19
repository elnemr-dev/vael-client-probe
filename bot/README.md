# ESRO bot

## The application (what to run)

`EsroBot.exe` is the bot: one file, double-clicked, no installer and nothing else to install.
It needs .NET Framework 4.8, which ships with Windows 10 and 11.

- a character list on the left, with Add and Remove
- a toolbar with Start Client, Start Bot and Stop
- two tabs in the middle: Account (character name, account, password, PIN, game folder with
  Browse) and Bot options (Auto-Hunt, read potion thresholds, reconnect and its limits)
- a log pane across the bottom showing the same action lines that go into the session file
- a Send log button that zips the last session and opens the folder with the file selected

Start Client launches the game from the folder you picked. Start Bot drives the running client:
login, PIN, character select, world entry, the macro settings, then it watches the session and
reconnects when the server drops it. Stop asks the bot to close the game properly.

Settings are saved as you type and kept in `%APPDATA%\EsroBot\settings.json`, so the exe can
be moved anywhere.

Movement, Auto Store and the companion auto-loot switch are shown disabled and marked not yet.
If they are asked for, the log records the refusal.

The rest of this file describes the engine the application drives.

A Windows bot for the ESRO client: it launches the game, logs in with the account, password
and PIN from a config file, gets past the character lock, selects the character, enters the
world, turns Auto-Hunt on, reads the Auto-Potion thresholds without changing them, keeps the
session alive, and logs back in by itself when the server drops the session.

Version 0.1.0. Built 2026-12-19 from what the probe runs proved on real hardware.

## What it does today

| stage | state |
| --- | --- |
| launch the client through `Silkroad.exe` | proven on the runner |
| type account and password | proven |
| character lock PIN on the keypad | proven |
| leave character creation, select character, press Start | proven |
| enter the world | proven, but the bot detects the world by a screen change, not by a marker |
| open the macro panel | proven |
| turn Auto-Hunt on | proven |
| read the Auto-Potion HP and MP thresholds | code written, never run to completion; the dialog is only read, never written |
| keep the session alive and log every 30 s | new in this build |
| reconnect after a drop | new in this build |
| close the client cleanly at the end | new in this build |

## What it does not do, and says so in the log

- **Movement**: not implemented. The character will not be moved anywhere.
- **Auto Store**: not implemented. It needs an NPC in town and therefore movement.
- **Auto-Loot switch**: the companion's auto-loot window has never been found in this client.
  If the config asks for it, the bot logs that it refused rather than pretending.
- **Gold tracking**: gold readings on the runner moved in both directions with nothing bought
  or sold, so the bot does not claim to track gold.

Nothing here touches the anti-cheat, and nothing changes the game account.

## Requirements

- Windows 10 or 11, 64-bit, real hardware (not a virtual machine: the server closes the
  connection on a VM a few seconds after the character enters the world).
- The ESRO client installed. Point `client.root` at its folder in the config.
- An **unlocked, logged-in desktop**. The bot drives the game with `SendInput` and reads it
  with `PrintWindow`; a locked screen stops both. Turn off sleep and the lock screen.
- **Administrator PowerShell**, because the first run sets DEP, an HKLM registry key and the
  compatibility flag. See `docs/RUN_ON_WINDOWS.md` in the repository for the full list.
- The game must not already be running, and nobody else may be logged into the account: the
  server refuses a second login with "the account is already open".

## First run

1. Copy `config.example.json` to `config.json` in this folder.
2. Fill in `account.username`, `account.password` and `account.pin`. Keep this file private.
3. Check `client.root` points at the game folder (the one containing `SRO_Client_VTX.exe`).
4. Open PowerShell as administrator, then:

```
powershell -ExecutionPolicy Bypass -File esro-bot.ps1
```

To stop the bot cleanly, create an empty file named `STOP` in this folder; it closes the
client and writes the log. Otherwise it stops by itself after `session.maxMinutes` (0 means
no limit) or after `session.maxReconnects` drops.

## The log, and what to send back

Every run writes a folder under `logs\`:

```
logs\esro-session-20261219-215500\
    session.log        <- the one to send: one line per action, plain wording
    detail.log         <- technical detail: exact coordinates, pixel readings, socket state
    screenshots\       <- what the screen looked like at each stage
logs\esro-session-20261219-215500.zip   <- both files and the screenshots in one archive
```

The bot prints the path of the zip at the end of every run, and writes it even when it fails
early. Send the zip.

`session.log` starts with a header so a log makes sense on its own:

```
ESRO bot session log
===================
bot version   : 0.1.0
started       : 2026-12-19 21:55:00
computer      : DESKTOP-XXXX
windows       : Microsoft Windows 11 Pro build 22631
screen        : 1920x1080
powershell    : 7.4.6
client window : 806x629 class=MaxiGuard title=[Capo080] ESRO 110
account       : capo080 (password not written to this file)
character     : capo081
client folder : D:\esro\client
settings      : autoHunt=True readPotionThresholds=True autoLoot=False movement=False autoStore=False
reconnect     : on drop=True max=10 delay=30s

Every line below is one action the bot took, oldest first.

21:55:01  start       bot 0.1.0 starting
21:55:01  config      loaded D:\esro-bot\config.json
21:55:01  client      client folder D:\esro\client
21:55:01  session     starting session attempt 1
21:55:02  launch      starting Silkroad.exe (attempt 1)
21:55:31  launch      client window is up: 806x629 class=MaxiGuard title=[Capo080] ESRO 110
21:55:32  login       typing the account name and password
21:55:44  login       the login form was accepted
21:55:46  pin         opening the character lock
21:55:48  pin         entered 4 of 4 digits
21:55:58  pin         character lock submitted
21:56:03  character   leaving the character creation screen
21:56:14  character   selecting the character and pressing Start (capo081)
21:56:16  world       waiting for the world to load
21:56:25  world       the screen changed away from character select; assuming the world is up (not pixel-verified)
21:56:26  settings    opening the macro panel
21:56:27  settings    turning Auto-Hunt on
21:56:30  settings    reading the Auto-Potion thresholds (nothing is changed)
21:56:32  settings    Auto-Potion HP threshold is 72% (read from the client, not changed)
21:56:32  settings    Auto-Potion MP threshold is 55% (read from the client, not changed)
21:56:34  settings    closing the macro panel
21:56:35  watch       watching the session; the bot will reconnect if the server drops it
21:57:05  watch       still in the world, socket 51.254.3.210:18017=Established
...
```

When a drop happens, the log says so and then shows the reconnect:

```
22:14:02  watch       the server disconnected the session (socket: none)
22:14:02  close       closing the client so the session ends cleanly
22:14:14  reconnect   waiting 30 seconds before logging back in (drop 1 of 10)
```

## Config fields

| field | meaning |
| --- | --- |
| `account.username`, `account.password`, `account.pin` | the login. The PIN is clicked on the client's keypad, never typed into a field |
| `character.name` | only used in the log, so a log says which character it was |
| `client.root` | the game folder |
| `client.launcher` | `Silkroad.exe`, the patcher that starts the client |
| `client.process` | `SRO_Client_VTX` |
| `client.expectedWindow` | `806x629`. If the real window differs the bot logs a warning, because the click offsets were measured at that size |
| `session.reconnectOnDrop` | log back in when the server drops the session |
| `session.maxReconnects` | how many times before giving up |
| `session.reconnectDelaySeconds` | wait between attempts |
| `session.maxMinutes` | 0 for no limit |
| `session.heartbeatSeconds` | how often the log says the session is still alive |
| `features.autoHunt` | turn Auto-Hunt on after entering the world |
| `features.readPotionThresholds` | read the Auto-Potion sliders. It never writes them |
| `features.autoLoot`, `features.movement`, `features.autoStore` | not implemented; asking for them writes a line in the log saying they were refused |

All click positions are offsets inside the game window, never screen coordinates, so the bot
does not care about the monitor resolution or where the window sits. The window itself is a
fixed 806x629 frame drawn by the client.

## What is untested

The individual steps were each proven on the runner, but this assembled program has never run
end to end. The first real run is the test. The log is built for exactly that: it records every
step, so a session that stops halfway says where and why.
