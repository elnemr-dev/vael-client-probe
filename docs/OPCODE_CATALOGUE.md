# ESRO opcode catalogue

Living document. Every probe run adds its dumps under `docs/packets_*.txt`, and this file is updated from them rather than rebuilt.

## Method

The probe runs `pktmon start --capture --pkt-size 0` before the client logs in and stops it after the movement or combat stages, so one capture covers login, character select, world entry and the action stages of that run. `pktmon etl2txt` produces the text dumps, which are committed as `docs/packets_<label>.txt`. Every line carries an absolute timestamp, direction, addresses and ports, declared length, opcode and the first bytes of the payload. The scan behind the tables below parses those lines and counts opcodes by direction.

pktmon records each packet more than once on the loopback path, so raw counts are inflated by a constant factor; the counts here are for ordering, not for traffic volume.

## Framing

Two bytes little-endian length, two bytes little-endian opcode, then that many payload bytes.

Example, a move request: `09 00 | 21 70 | a6 4e 01 a8 60 14 05 9b fe 3e 02` is length 9, opcode 0x7021, nine payload bytes.

## Identified

| action | direction | opcode | payload length | one clean example | confidence |
| --- | --- | --- | --- | --- | --- |
| keepalive | client to server | 0x2002 | 2 | `00 00 02 20 c8 55` | confirmed, every ~5 s |
| session blob after world entry | client to server | 0x2113 | 1026 | `02 04 13 21 df a3 02 02 00 ...` | observed once per session, purpose unknown |
| move request | client to server | 0x7021 | 9 | `09 00 21 70 a6 4e 01 a8 60 14 05 9b fe 3e 02` | confirmed: one per arrow press, about 100 ms after keydown; the last two bytes are a per-request sequence token that steps down by 0x0100 each request |
| move reply | server to client | 0xb023 | 20 | `14 00 23 b0 00 00 14 96 21 00 a8 61 ce 9a 96 43 ...` | confirmed: answers 0x7021 within 161 to 190 ms and echoes the request token |
| entity broadcast | server to client | 0xb021 | 14, 24, ... | `18 00 21 b0 00 00 e5 da 1e 00 01 a8 60 fc 04 ...` | confirmed: entity id at bytes 2-5, kind at 6, region at 7-8, x at 9-10, y at 11-12, all little endian. See the section at the end for the correlation that attributes them |

## Observed but not attributed

These appear in the dumps and are still unknown. Listed so a later run can attribute them instead of rediscovering them.

| direction | opcode | declared payload length | one example | where it appears |
| --- | --- | --- | --- | --- |
| client to server | 0x7045 | 4 | `04 00 45 70 f4 a4 8c c7 21 00` | very frequent during movement and combat stages, 348 times in one capture |
| client to server | 0x704f | 2 | `02 00 4f 70 c9 66 fb 01` | eight times in the hunting capture, near move requests |
| client to server | 0x7074 | 11 | `0b 00 74 70 ec b2 01 04 7e 27 00 00 01` | 240 times in one capture |
| client to server | 0x70c5 | 9 | `09 00 c5 70 a9 4f 0e dc 21 00 08 90 c7 21 00` | 60 times in one capture |
| server to client | 0xb024 | 4 | `04 00 24 b0 ...` | follows some 0x7021 exchanges |
| server to client | 0xb034 | 11 | `0b 00 34 b0 00 00 11 1c 0e dc 21 00 fe 1f 00 00 00` | 60 times in one capture |
| server to client | 0xb045 | 12 | `0c 00 45 b0 00 00 01 8c c7 21 00 01 00 00 00 00 01 05` | 340 times in one capture |
| server to client | 0xb070 | 44 | `2c 00 70 b0 00 00 01 02 30 a1 00 00 00 8c c7 21 00 ...` | 296 times in one capture |
| server to client | 0xb071 | 25 | `19 00 71 b0 00 00 01 7e 9a 03 00 8c c7 21 00 01 01 ...` | 112 times in one capture |
| server to client | 0xb074 | 2 | `02 00 74 b0 00 00 01 01` | 444 times in one capture |
| server to client | 0x300c | 15 | `0f 00 0c 30 00 00 06 0c f0 b1 00 00 07 00 4c 61 70 6c 61 63 65` | carries the string "Laplace" |
| server to client | 0x3015 | 56 | `38 00 15 30 00 00 8d 07 00 00 e6 10 0b 00 a8 60 7e c9 ...` | frequent, 112 times in one capture |
| server to client | 0x3016 | 4 | `04 00 16 30 00 00 9b 10 0b 00` | 188 times in one capture |
| server to client | 0x3017 | 3 | `03 00 17 30 00 00 02 01 00` | 20 times in the hunting capture |
| server to client | 0x3018 | 0 | `00 00 18 30 00 00` | 4 times |
| server to client | 0x3019 | 4 | `04 00 19 30 00 00 34 00 00 00` | 16 times |
| server to client | 0x3036 | 5 | `05 00 36 30 00 00 0e dc 21 00 11` | 4 times |
| server to client | 0x303d | 36 | `24 00 3d 30 00 00 09 00 00 00 0a 00 00 00 3f 00 00 00 ...` | 4 times, looks like a list of small integers |
| server to client | 0x304e | 6 | `06 00 4e 30 00 00 04 01 76 c4 21 00` | 68 times |
| server to client | 0x3052 | 5 | `05 00 52 30 00 00 06 27 00 00 00` | 8 times |
| server to client | 0x3056 | 21 | `15 00 56 30 00 00 8e c7 21 00 cc 03 00 00 ...` | 12 times |
| server to client | 0x3057 | 11 | `0b 00 57 30 00 00 f8 db 21 00 01 00 01 74 01 00 00` | 296 times |
| server to client | 0x30bf | 6 | `06 00 bf 30 00 00 84 c7 21 00 01 02` | 328 times, always paired with 0x30d0 |
| server to client | 0x30cf | 6 | `06 00 cf 30 00 00 7e f8 db 21 00 01` | 12 times |
| server to client | 0x30d0 | 12 | `0c 00 d0 30 00 00 84 c7 21 00 00 00 40 41 00 00 04 42` | 304 times |
| server to client | 0x3809 | 2 | `02 00 09 38 00 00 01 8c` | 8 times |
| server to client | 0xc9dd | 33794 | `02 84 dd c9 ea ef 40 bf 13 d5 dc 6e c3 05 ...` | once, large, encrypted-looking |

## Known negatives

- 0xb021 does carry the character position, corrected 2026-12-19. The earlier check looked for the values 6419, 6411, 1110 and 1097 and did not find them; the position is not one of those values, it is the region/x/y triple that the client's own move request predicted. See the section at the end.
- A TCP connection to port 18017 being open does not prove the session is alive, and its closing does not prove the session is dead. The only reliable signal found so far is the disconnect dialog pixel at client (405, 365).

## Still to capture

These are the actions the bot needs that have no row yet:

- target selection
- basic attack
- damage dealt and damage received
- loot pickup, gold and item
- potion use, HP and MP
- skill use
- level up
- chat send and receive
- stat increase, Intelligence
- skill level increase

The run that captures one of these should isolate it: one action, one capture, a screenshot immediately before and after, and the label written into the dump filename. A row goes in this table only with a clean example and a timestamp that ties it to the action.

## Sources

- `docs/packets_cal.txt`, `docs/packets_move.txt`, `docs/packets_hunt.txt`, `docs/packets_session.txt`, `docs/packets_predeath.txt` from commit 435f39a
- earlier: run 85 commit 44a7dcf, run 91 commit dd2fe1d, run 92 commit a2547a0
- server: 51.254.3.210, session port 13006, launcher port 11101

## Attributed 2026-12-19: our own position, and our own entity id

Two frames carry a world position with the same five fields, and they agree with each other.

Move request, client to server, opcode 0x7021, 9-byte payload:

    42 22 01 a8 60 c3 04 a7 fe
    |  |___|  |___|  |___|  |__|
    |   seq    region   x      y

- byte 0: a per-request flag that varies (0x42, 0x8a, 0x55, 0xdd seen); not yet attributed
- bytes 1-2: u16 that changes per request; not yet attributed
- bytes 3-4: u16 region id, little endian (24744 = 0x60a8, 25000 = 0x61a8 seen)
- bytes 5-6: i16 x
- bytes 7-8: i16 y

Server broadcast, opcode 0xb021, 14 bytes or more, same layout in the first 13 bytes:

    00 00 e3 87 21 00 01 a8 61 9a 02 5d ff bf 05
    |___| |_________|  |  |___|  |___|  |___|  |__|
     pad    entity id  kind region   x      y    extra

- bytes 0-1: zero
- bytes 2-5: u32 entity id
- byte 6: kind, 1 in every movement broadcast seen
- bytes 7-8: region, bytes 9-10: i16 x, bytes 11-12: i16 y
- bytes 13+: extra fields in the longer variants (24 bytes seen)

### The check that makes this an attribution rather than a guess

In `packets_hunt.txt`, the client asked to move to (666, -163) in region 25000; 92 ms later
the server broadcast entity 2197475 at (666, -163) in region 25000. The next request,
(502, -270), was broadcast 106 ms later by the same entity id at the same coordinates.

In `packets_move.txt`, a different session and a different character: the request
(1219, -345) in region 24744 was broadcast 112 ms later by entity 2235850 at those
coordinates.

So: the broadcast is the server's own statement of where our character is, the client's
request predicts it, and the entity id in that broadcast is our own id. The id is stable
inside a session (2197475 in one, 2235850 in the other) and differs between characters.

Still to confirm on the user's machine, with the bot moving and logging: that the same five
fields appear in his client's traffic, and that the broadcast follows his movement the way
it followed ours. Until his own run shows it, this is two VM sessions, not his client.
