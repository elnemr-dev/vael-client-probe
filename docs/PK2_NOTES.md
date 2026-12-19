# pk2 archives: what we know, and the reader we built

Written 2026-12-19, before the first scan of the ESRO client's own files.

## Container

- 256-byte header: 30-byte signature `JoyMax File Manager!`, 4-byte version
  (`0x01000002` on retail), 1-byte encrypted flag, 16 key-check bytes, 205 reserved.
- Then blocks of 20 entries, 2560 bytes each, chained through the last entry's next pointer.
- Entry, 128 bytes: type (0 empty, 1 folder, 2 file), name (89 bytes), create time,
  modify time, position (data offset for a file, first child block for a folder),
  size, next-chain pointer, 2 bytes of padding.

## Encryption

- Only the directory blocks are encrypted, and only when the header flag is set.
- File contents are neither encrypted nor compressed.
- Key: the password `169841` for international Silkroad, XORed byte by byte with the
  fixed salt `03 F8 E4 44 88 99 3F 64 FE 35`, then Blowfish in the little-endian variant.

Sources: srodevs.gitbook.io pack-file notes, open-documentation pk2 page, and the
Veykril/pk2 architecture notes.

## The reader

`tools/pk2` builds `EsroPk2.exe`, a read-only console tool:

    EsroPk2.exe [-selftest] [-key 169841] [-max 400] [-get <path>] [-out <folder>] <file.pk2> ...

It prints the header facts, tries the password with all four combinations of block word
order and key word order, believes only the one that turns the first block into a real
directory, walks the tree, and writes `EsroPk2-<name>.txt` next to the archive. The report
lists paths, counts, and every file whose name looks like game data with its first bytes,
which is how we learn whether the content is plain.

Its first line is a Blowfish self-test against the three published test vectors, so a FAIL
there means the cipher is wrong before any of the rest is worth reading.

## What we expect the files to hold

- Media.pk2: under international Silkroad, `server_dep/silkroad/textdata` lives here -
  itemdata, characterdata_XXXXX, skilldata, monster and NPC tables. This is where a model
  or type id becomes a name, a level and a type.
- Data.pk2: region and map data, plus the remaining text tables depending on the version.

The scan settles it. Nothing here is asserted as fact about ESRO's files until then.

## Not doing

No reading of the game client's memory. The client runs MaxiGuard; memory reads are what it
exists to catch, and the account is the thing at risk. Live state comes from the network
packets we already capture.

## The launcher's arguments, measured twice

The launcher starts the client with a command line like:

    "F:\games\ESRO (110)\ESRO\SRO_Client_VTX.exe" 3409338 /22 0 0

and on the next launch the same command line read `5311584 /22 0 0`. The first number is
different every launch, so it is produced per launch and is not a port or an id we can
predict or hardcode. A direct start of the client with arguments recorded from an earlier
launch cannot work, which is why the bot starts through Silkroad.exe and lets the launcher
produce that number.

The launcher was still running at handover on one launch and already gone on another, so its
exit must never be read as a failure: only the client's own window says whether the game
started.
