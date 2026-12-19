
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
