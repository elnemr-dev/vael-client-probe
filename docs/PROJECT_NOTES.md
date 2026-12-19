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
