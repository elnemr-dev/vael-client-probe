# The packet filter (WinDivert)

The client decides for itself where the server is: the address is not in the game folder, not
in the registry, and not in any executable as text. So the bot can either be told the address
by a configuration file (it cannot, there is none), or it can stand between the machine and
the wire. This is the second one.

WinDivert 2.2.2, https://reqrypt.org/windivert.html, LGPL v3. The two files that matter are
`WinDivert.dll` (47,616 bytes) and `WinDivert64.sys` (94,144 bytes), both unmodified from the
official `WinDivert-2.2.2-A.zip`. They travel inside `EsroBot.exe` and are unpacked to
`%LOCALAPPDATA%\EsroBot\windivert` the first time one of the modes below is used.

## What it needs

- **Administrator.** `EsroBot.exe` already asks for it, so there is no new prompt.
- **A signed driver.** The pre-built `WinDivert64.sys` is signed; Windows loads it silently on
  the first `WinDivertOpen` and unloads it at the next reboot after the files are gone.
- **A filter expression**, for example
  `outbound and tcp and ip.DstAddr == 51.254.3.210 and tcp.DstPort == 18017`.
  Nothing outside the expression is touched: the filter is the whole scope of what this sees.

## The three modes

Set in `%APPDATA%\EsroBot\settings.json` under `redirect`:

    "redirect": { "mode": "off", "serverHost": "", "serverPort": 18017,
                  "listenPort": 18017, "relayPort": 18019 }

- `off` - nothing is loaded, nothing is installed. The default.
- `sniff` - every packet on the client's connection is **copied** to the bot and still
  delivered. It cannot break the connection. It also writes down every TCP connection any
  process opens and every DNS lookup, which is how the gateway address gets found.
- `redirect` - the client's packets to `serverHost:serverPort` are taken, their addresses
  rewritten to `127.0.0.1:listenPort`, and put back into the stack; the relay's answers are
  rewritten the other way. Sequence numbers are **not** translated: the client's SYN reaches
  the loopback stack with its own sequence number, so both stacks stay in the same sequence
  space and only four address fields move.

## Taking it off

`EsroBot.exe --remove-driver` stops and deletes the driver's service and removes the unpacked
files. Closing the bot and rebooting does the same thing. The game folder is never touched, so
there is nothing to undo there.

## Testing it without the game

`EsroBot.exe --probe-driver` unpacks the two files, loads the library, opens a handle whose
filter matches nothing, and closes it again. It never sees a packet. That is the smallest
possible proof that this machine can run the redirect, and it is safe to run on its own.

## The risk that is real

A kernel driver is visible to anything that looks for one. Some antivirus products quarantine
`WinDivert64.sys` on sight (BitDefender is known to), which shows up as error 1275, "blocked by
security software". If that happens the redirect cannot run on this machine and the answer is
to take it back off, not to fight the antivirus.
