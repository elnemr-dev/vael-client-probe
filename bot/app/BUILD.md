# Building EsroBot.exe

The application is a .NET Framework 4.8 WinForms program. The runtime ships with Windows 10
(1903 and later) and Windows 11, so the exe needs nothing installed on the target machine.

The engine scripts `esro-bot.ps1` and `esro-lib.ps1` are embedded in the exe as resources and
unpacked to `%LOCALAPPDATA%\EsroBot\engine\` when the bot starts. Keep the copies in
`bot/app/engine/` in step with `bot/`.

## Build

```
dotnet build -c Release
```

Output: `bin/Release/net48/EsroBot.exe`, one file, about 85 KB.

Building on Linux works: the project pulls `Microsoft.NETFramework.ReferenceAssemblies` and
compiles against the .NET Framework reference assemblies. No Windows machine is needed to
produce the exe.

## What the app does with the engine

1. Writes the selected character's settings to `%APPDATA%\EsroBot\run-config.json` in the shape
   the engine expects.
2. Unpacks the embedded scripts to `%LOCALAPPDATA%\EsroBot\engine\`.
3. Runs `powershell.exe -NoProfile -ExecutionPolicy Bypass -File esro-bot.ps1 -ConfigPath ...
   -LogsRoot ...` and streams its output into the log pane.
4. Stop writes a `STOP` file that the engine checks every 250 ms, so the engine closes the game
   client properly before exiting. If the engine does not stop within 25 seconds the app kills
   it and closes the game window itself.

## Paths

| what | where |
| --- | --- |
| settings | `%APPDATA%\EsroBot\settings.json` |
| run config for the engine | `%APPDATA%\EsroBot\run-config.json` |
| unpacked engine | `%LOCALAPPDATA%\EsroBot\engine\` |
| session logs | `%LOCALAPPDATA%\EsroBot\logs\esro-session-<stamp>\` |

Nothing is stored next to the exe, so it can be moved anywhere.
