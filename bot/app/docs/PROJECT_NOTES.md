
## Where the server address comes from (2026-12-20)

It is not in the game folder, not in the registry, and not in any executable as text. The
answer, from the SRO coding community and consistent with the captures we have: the client
reads its **gateway** address from `DIVISIONINFO.TXT` (plus `GATEPORT.TXT`, default 15779)
inside `Media.pk2`, which is encrypted with the server's own key. The client only ever needs
the gateway. The gateway answers the login packet with opcode `0xA102`: one byte result, a
uint32 agent token, then a ushort length + string agent IP and a ushort agent port. The client
then opens a **second** TCP connection to that agent and sends `0x6103` with the token.

Our captures hold only the agent hop (`192.168.0.29:52848 <-> 51.254.3.210:18017`) because the
reader attached to a client that was already in the world. The gateway hop was never recorded.

Two consequences:

1. The connection watch (`Start-EsroWatch`) now starts **before** the client is launched and
   captures every TCP and UDP packet for one login, writing down each `CONNECT dst:port`, each
   DNS lookup, and the first 128 bytes of each new flow. That is where the gateway address and
   the A102 bytes will come from. The capture is kept as `gateway-watch.pcapng` in the session.
2. If the gateway hop can be redirected, the agent hop does not need to be: rewrite the agent
   IP and port inside A102 to `127.0.0.1:<port>` and the client connects to our relay by
   itself. That leaves exactly one flow to catch at the network layer, and it is the small one.

## The 0.7.4 run: two capture bugs (2026-12-20, 01:19-01:22)

Login worked and capo081 reached the world; both capture paths failed, for two separate
reasons, and both are now fixed in 0.7.6.

**The reader read the wrong connection.** The client process owned two established
connections: `192.168.0.29:64631 -> 51.254.3.210:18017` (the game) and
`192.168.0.29:63754 -> 142.251.150.14:443` (HTTPS, Google - the client or the guard opens it).
The old code sorted public addresses first and took whichever came first in the list, which was
the HTTPS one. Fifteen cycles captured 794,797 bytes of it and matched zero game packets. The
selection now ranks every connection (game port +1000, well-known service ports -1000, private
addresses -300), reads the best few at the same time, and lets the frame count decide which one
is the game after the first cycles.

**The watch captured nothing.** It started before the client, but `Enter-World` calls
`Start-EsroNet` internally to confirm the world by traffic, and that re-initialises pktmon -
which stops the watch's capture and then deletes and recreates the same ETL file at the start of
every cycle. The watch was reading a file the reader had already emptied. The watch now uses its
own file names, and the reader closes and parses the watch the moment it takes the capture over,
before any cycle runs.

Also recorded from this run: the game window's class is `MaxiGuard` and its title is
`SRO_Client`; the launcher hands the client the command line `SRO_Client_VTX.exe <number> /22 0 0`.
