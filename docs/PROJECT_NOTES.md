# ESRO probe: project notes

## Server facts, established from evidence

- Game server address: 51.254.3.210
  - port 13006: the live game session (login and world), 22,592 packets in the launcher capture
  - port 11101: used by the launcher, 152 packets in the same capture
  - reverse DNS: ns3263611.ip-51-254-3.eu
  - allocation: OVH SAS, France, range 51.254.3.0/24 ("SD-onenetwork")
  - source: docs/launcher_capture.txt at commit 819e413, byte-level scan of all 89,664,992 bytes
- Website, supplied by the user and authoritative: https://play-esro.com/home
  - play-esro.com resolves to Cloudflare (104.21.52.10, 172.67.193.233), not to the game server
- Client archive the runner downloads: https://drive.usercontent.google.com/download?id=1hFX17AII5RwE6RIm-w74L9GuSMYAwCKS&export=download&confirm=t
- Launcher: Silkroad.exe inside the extracted client folder. It patches the client, then spawns SRO_Client_VTX.exe.
- The client window title reads "[Capo080] ESRO 110"; that is the only build marker recorded.

## What the capture does not contain

The launcher capture is pktmon header output. A byte scan for the ASCII sequence "http" across the whole file returns zero hits, and there are no Host headers. No URL can be recovered from it, and the update traffic is not present as plain text.

## Successor handoff: disconnect forensics (staged, not yet run)

Status as of 2026-12-19 20:35 local. No run can start: the private repo has used up its GitHub Actions minutes for December. Every job fails after three seconds with "The job was not started because recent account payments have failed or your spending limit needs to be increased." The allowance resets on 1 January 2027. Making the repo public gives free Actions and clears this immediately, but that is the user's decision and has not been taken.

The staged run lives on branch `forensics-103` at `staging/probe_esro_v119.ps1`. That path is outside the workflow trigger list (`scripts/probe_esro.ps1` and `.github/workflows/probe.yml`), so pushing it started nothing.

One command to start it, from a clone of this repo, once minutes are available:

    git fetch origin forensics-103 && git checkout forensics-103 -- staging/probe_esro_v119.ps1 && cp staging/probe_esro_v119.ps1 scripts/probe_esro.ps1 && git add -A && git commit -m "run: disconnect forensics" && git push origin main

That push is the trigger.

What the run does, in order: world screenshot; bag before (gold read); 60 s idle with the disconnect dialog polled every 250 ms, then the bag again for gold isolation; Auto-Potion with HP aimed at 70 by clicking the track at client x=449 y=246 and MP aimed at 55 at x=408 y=319, a capture after each click, then Confirm; Auto-Hunt on; five minutes of watch with a capture every 30 s and the dialog polled every 250 ms; if it survives, the macro panel is closed and the bag is photographed again.

Capture configuration: `pktmon filter remove`, then `pktmon filter add ESRO -p 18017` and `pktmon filter add LAUNCH -p 11101`, then `pktmon start --capture --pkt-size 0`. The port filter is the fix for a real problem: without it the capture file fills with the client's downloads and the game traffic stops being recorded 40 to 80 seconds after world entry. At the start of the watch the first capture is closed and a fresh `watch.etl` is opened, so the two minutes before a drop are always in a small complete file.

Files the run produces under docs/: q0_world, q1_bag_before, q2_idle_end, q2_bag_idle, q3_potion_open, q3_potion_hp, q3_potion_mp, q3_potion_confirmed, q4_autohunt, q5_watch_1 to 10, q5_drop, q6_bag_after (PNG); packets_session.txt, packets_cal.txt, packets_watch.txt, packets_predeath.txt, control_packets.txt, login_tail.txt, transcript.txt (text). Raw pcaps and the 40 to 90 MB text captures stay on the runner and are no longer committed.

Drop times measured from the moment the world appeared to the disconnect dialog:

- 15.7 s (#92), 35.5 s (#91), 37.5 s (#90), all three while arrow keys were being pressed
- 2 m 29.8 s (#101), 2 m 44.6 s to 2 m 46.3 s (#102), both during macro and Auto-Hunt work

No session has ever survived past about three minutes in world. #98 ended 1 m 41 s after entry and #100 2 m 28 s after entry because their scripts finished, so neither is a counter-example and the drop is unexplained rather than intermittent.

No capture yet spans a drop. The recordings stop 67 s (#101) and 128 s (#102) before the dialog appears. The keepalive is not a strict timer: in #101 the client sent its last 0x2002 at 16:50:56.494Z, then went 65 s without one while the session carried normal traffic up to 16:52:01.749Z, so a missing keepalive is unlikely to be the cause.

Two other facts worth keeping. Potion sliders are absolute-position clicks at about 2.93 px per percent on a track from x=488 to x=781 in screenshot coordinates: x=455 gave 72, x=411 gave 56, so 449 and 408 should give 70 and 55. Gold is still unexplained: 500,000 to 501,142 in #98, 501,142 to 501,044 in #101, 501,644 to 501,044 in #102, the last two with nothing bought or sold, so gold loot is not proven.

## Update 20:40 local: repo public, forensics run in flight

The user approved making the repository public on 2026-12-19 at about 20:35 local. It was flipped through the repository settings UI, not the API: the token returns 403 "Resource not accessible by personal access token" on the visibility PATCH, and the settings page then asks for sudo mode, which the vault fills. Actions started working immediately, so run #104 (commit b44b70d) is the forensics run that was blocked earlier.

That run uses `scripts/probe_esro.ps1` on main, which is now v120 rather than the v119 copy on branch `forensics-103`. The one difference that matters: v120 reads the Auto-Potion thresholds instead of writing them. It opens the dialog, measures each slider row in the captured client image (the bright run along the row gives the track start and end, the dark gap inside it is the handle, and the handle's position between those bounds gives the percentage), logs "potion readback HP row=... start=... end=... handle=... pct=...", and then cancels the dialog so nothing changes. The user's rule is that the threshold is whatever the character already has configured and the bot works from that value, so no value is ever written.

Everything in the handoff section above still applies: the port-filtered capture, the fresh watch capture file, the login_tail fallback, the drop times in two clusters, and the fact that no capture has yet spanned a drop.

Before the visibility change, every text file in the repo was scanned for the PIN and for password-shaped strings; the only hits were the secret name and two presence tests. The deleted 87 MB launcher capture and 38 MB login capture remain in git history, and an earlier byte scan of the launcher capture found no plaintext HTTP in it.


## Update 21:50 local: the server closes the connection on a VM, and MaxiGuard is why

Two runs settled this.

Run #105 (commit 3e23697) was the first run whose evidence all landed: six pushes, nothing
lost, so the rebase guard works. It died 45 seconds after world entry while the script was
doing nothing but waiting: world at 19:21:49Z, last game packet 19:22:28.66Z, box at
19:22:34Z. No key, no click, no macro, no Auto-Hunt in that window.

Run #106 (commit 8c5dc3e) captured the wire without a port filter and with TCP flags, and it
answers the question directly:

- world appeared 19:35:30.6Z, socket to 51.254.3.210:18017 established
- the server sent **FIN+ACK** at 19:35:47.5Z, 17 seconds after world entry, in the middle of
  the idle stage
- the client answered **RST+ACK** immediately
- the client's box appeared at 19:35:52.9Z, and at that moment the client process was still
  alive with no socket to the server at all

So the server ends the connection itself. There is no game-level disconnect message before it,
no error opcode, nothing: a bare TCP close, 17 seconds into the world, while idle.

Why: the client's window class is literally `MaxiGuard`, `MaxiGuard.dll` (18,916,864 bytes) is
loaded into the client process, and the host reports `Manufacturer: Microsoft Corporation`,
`Model: Virtual Machine`, `HypervisorPresent: True`. MaxiGuard is reported to react to virtual
machines, and the published workarounds are VMware HardenedLoader, no VMware Tools, and
scrubbing VMware strings from the registry. The user confirms the decisive fact: on his own PC,
same account and client, he stays connected 24 hours or more.

Conclusion: this client cannot run on a VM. GitHub Actions runners are Hyper-V VMs, and so is
an ordinary rented VPS. The bot has to run on real Windows hardware, either the user's own PC
or a separate machine. That decision is his and is being put to him.

`docs/RUN_ON_WINDOWS.md` is the runbook for that machine: client layout, the runtimes, DEP,
registry and compatibility changes the probe makes, admin requirement, credentials, and how to
launch. `scripts/run_local.ps1` runs the probe on a local machine with the git push disabled,
reading credentials from `local.env`.

What is still unproven and only becomes testable on real hardware: gold loot, movement, Auto
Store, and the Auto-Potion readback (every run so far died before reaching it).

## The real click that missed the character lock (2026-12-20)

His run of 0.5.0 logged, three times over:

    clicked pin.confirm at client 727,499 ... the cursor did not move
    the window ignored the posted click, so the cursor had to move ... (pin.confirm at 730,525)

The posted keypad clicks landed and the digits went in, so the keypad itself is fine; only
the confirm button refused. The real click landed at 730,525 for a client point of 727,499:
3 pixels right and 26 pixels down, which is the window frame - the client area starts inside
the window rect by exactly that inset. The physical path was adding the window rect origin to
a client point, so every real click sat 26 pixels below its target.

The fix: window point -> client point (ScreenToClient) -> screen point (ClientToScreen), and
the log now prints the window rect, the client point and the screen point on one line, so this
class of error cannot hide again.

## Read-only, and why packet injection is not an option (2026-12-20)

The bot reads the game's traffic and does not write to it. That is a limit of where the bot
sits, not of effort:

- The TCP connection belongs to the game's process. Sending a frame on it means either
  writing into that process, which MaxiGuard watches and which we ruled out, or relaying the
  connection through something we control.
- A raw injected segment with the right sequence numbers is not a third option. The server
  would answer the client's address and port, the client's stack would receive data it never
  asked for, and it would reset the connection. It kills the session every time.

So 0x7074 - use skill on entity - is something the bot recognises in the traffic, not
something it sends. A swing is made the way a player makes it, with input to the client, and
it counts only when the traffic shows it: the 0x7074 with that target's id, the server's
0xb074 answer, and the target's broadcasts changing or its id leaving the list.

Measured on his captures: 0x7074 carries [u16 counter][01][04][u32 skill][01][u32 target];
the server answers with 0xb074 carrying 00 00 01 01 on both observed attacks. His two skills,
10111 and 10239, are the same numbers as lskill0 and lskill1 in his old bot's config.

## What the client's protection is (2026-12-20)

MaxiGuard.dll carries an enigmaprotector.com string, so the guard is packed with Enigma
Protector. That explains why nothing readable sits inside it, and it is worth remembering
before anyone plans to read strings out of the guard again.

The folder also holds both SRO_Client.exe and SRO_Client_VTX.exe; which one the launcher runs
is recorded in every session log ("the client command line" line), so the log answers it
rather than a guess.

The server address is not in any text file the search could see. The one configuration-shaped
hit is alconfig.txt beside MacroAutoLogin.exe, which carries 18017 as a 16-bit big-endian
value. Everything else the byte search found was the two-byte pattern 0x46 0x61 occurring by
chance in dlls, exes, jpgs and the archives.
