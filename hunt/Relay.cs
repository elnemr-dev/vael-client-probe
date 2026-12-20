using System.Diagnostics;
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

namespace EsroHunt
{
    /// <summary>
    /// One hop of the game: the client connects to us because its name points at this machine, and
    /// we connect to the real server. Everything passes through, and once the handshake has gone by
    /// we can read every frame and add our own.
    ///
    /// The client's own counter has to keep stepping in step with what the server expects, so from
    /// the moment we start adding frames we re-encode the client's frames as well. That is the only
    /// way two writers can share one sequence.
    /// </summary>
    class Hop
    {
        public string Label;
        public string ListenIp;
        public int ListenPort;
        public string RealHost;
        public int RealPort;

        TcpListener _listener;
        TcpClient _client, _server;
        NetworkStream _cs, _ss, _upStream;
        long _frames;
        double _worstMs;
        readonly List<byte> _pending = new List<byte>();
        bool _running;

        // the client to server direction
        bool _secured;
        Blowfish _outCipher;
        Sec.Counter _outCounter;
        Sec.Checksum _outCrc;

        // the server to client direction, needed when we rewrite an address inside a frame
        Blowfish _inCipher;
        Sec.Counter _inCounter;
        Sec.Checksum _inCrc;
        bool _securedIn;

        /// <summary>Lets the gateway hop point the client at us instead of at the real server.</summary>
        public Func<SilkFrame, byte[]> Rewrite;

        // what the handshake told us
        public Silk.Setup Setup;
        public byte[] Answer;
        public uint SharedKey;
        public bool KeyRecovered;
        public string Note = "";

        public bool Ready { get; private set; }
        public bool ClientConnected { get { return _client != null; } }

        /// <summary>Raised for every frame the server sends, decrypted where we could.</summary>
        public event Action<Hop, SilkFrame> OnServerFrame;
        readonly object _upLock = new object();
        readonly object _downLock = new object();

        /// <summary>Raised once the handshake is done and frames can be sent to the server.</summary>
        public event Action<Hop> OnReady;

        public void Start()
        {
            _listener = new TcpListener(ListenIp == null ? IPAddress.Any : IPAddress.Parse(ListenIp), ListenPort);
            _listener.Start(4);
            _running = true;
            var t = new Thread(AcceptLoop) { IsBackground = true };
            t.Start();
        }

        public void Stop()
        {
            _running = false;
            try { if (_listener != null) _listener.Stop(); } catch { }
            try { if (_cs != null) _cs.Close(); } catch { }
            try { if (_ss != null) _ss.Close(); } catch { }
            try { if (_client != null) _client.Close(); } catch { }
            try { if (_server != null) _server.Close(); } catch { }
        }

        void AcceptLoop()
        {
            while (_running)
            {
                TcpClient incoming;
                try { incoming = _listener.AcceptTcpClient(); }
                catch { return; }
                try
                {
                    Program.Log("[" + Label + "] the client connected to us on " + ListenPort);
                    var server = new TcpClient();
                    server.Connect(RealHost, RealPort);
                    server.NoDelay = true;
                    incoming.NoDelay = true;
                    _client = incoming; _server = server;
                    _cs = incoming.GetStream(); _ss = server.GetStream();
                    Program.Log("[" + Label + "] we are connected to the real server " + RealHost + ":" + RealPort);

                    var up = new Thread(() => Pump(_cs, _ss, true)) { IsBackground = true };
                    var down = new Thread(() => Pump(_ss, _cs, false)) { IsBackground = true };
                    up.Start(); down.Start();
                }
                catch (Exception ex)
                {
                    Program.Log("[" + Label + "] the hop could not be opened: " + ex.Message);
                    try { incoming.Close(); } catch { }
                }
            }
        }

        /// <summary>Moves bytes one way, one frame at a time, and re-encodes what goes up.</summary>
        void Pump(NetworkStream from, NetworkStream to, bool fromClient)
        {
            if (fromClient) _upStream = to;
            var buffer = new byte[16384];
            try
            {
                while (_running)
                {
                    int n = from.Read(buffer, 0, buffer.Length);
                    if (n <= 0) break;
                    lock (_pending)
                    {
                        for (int i = 0; i < n; i++) _pending.Add(buffer[i]);
                    }
                    if (fromClient) DrainUp(to);
                    else DrainDown(to);
                }
            }
            catch (Exception ex)
            {
                if (_running) Program.Log("[" + Label + "] " + (fromClient ? "up" : "down") + " stream ended: " + ex.Message);
            }
            Program.Log("[" + Label + "] " + (fromClient ? "the client's" : "the server's") + " connection closed");
        }

        // ------------------------------------------------------------------ client to server
        void DrainUp(NetworkStream to)
        {
            while (true)
            {
                byte[] raw;
                lock (_pending)
                {
                    if (_pending.Count < 2) return;
                    int size = _pending[0] | (_pending[1] << 8);
                    bool enc = (size & 0x8000) != 0;
                    int content = size & 0x7FFF;
                    int need = 2 + (enc ? Silk.FindEncryptedLength(content + 4) : 4 + content);
                    if (_pending.Count < need) return;
                    raw = _pending.GetRange(0, need).ToArray();
                    _pending.RemoveRange(0, need);
                }
                if (!_secured || _outCipher == null)
                {
                    // no key: the bytes go through untouched rather than breaking his session
                    HandlePlainUp(raw, to);
                    continue;
                }
                // the client's own bytes go through exactly as they came; we only watch them.
                // re-encoding a frame that did not need changing is one more way to break his session.
                var t0 = Stopwatch.GetTimestamp();
                lock (_upLock)
                {
                    if (_outCounter != null) _outCounter.Next();
                    to.Write(raw, 0, raw.Length);
                }
                var ms = (Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency;
                if (ms > _worstMs) _worstMs = ms;
                _frames++;
                if (_frames % 200 == 0)
                    Program.Log("[" + Label + "] " + _frames + " frames through, worst added delay " + _worstMs.ToString("0.0") + " ms");
            }
        }

        void HandlePlainUp(byte[] raw, NetworkStream to)
        {
            // during the handshake nothing is encrypted; the frames go out untouched and our own
            // counter is stepped so it stays in step with the client's
            ushort size = BitConverter.ToUInt16(raw, 0);
            ushort opcode = BitConverter.ToUInt16(raw, 2);
            if (opcode == 0x5000 && size >= 12)
            {
                Answer = new byte[size];
                Buffer.BlockCopy(raw, 6, Answer, 0, size);
            }
            if (opcode == 0x9000 && Setup != null && !_secured) FinishHandshake();
            lock (_upLock)
            {
                if (_outCounter != null) _outCounter.Next();
                to.Write(raw, 0, raw.Length);
            }
        }

        SilkFrame DecodeAndReencode(byte[] raw)
        {
            ushort size = BitConverter.ToUInt16(raw, 0);
            int content = size & 0x7FFF;
            var frame = new SilkFrame { Encrypted = true };
            byte[] plain;
            if ((size & 0x8000) != 0)
            {
                int cipherLen = Silk.FindEncryptedLength(content + 4);
                plain = _outCipher.Decrypt(Blowfish.Slice(raw, 2, cipherLen));
                frame.Opcode = BitConverter.ToUInt16(plain, 0);
                frame.Payload = Blowfish.Slice(plain, 4, Math.Min(content, plain.Length - 4));
            }
            else
            {
                frame.Opcode = BitConverter.ToUInt16(raw, 2);
                frame.Payload = Blowfish.Slice(raw, 6, content);
                plain = Blowfish.Slice(raw, 2, raw.Length - 2);
            }
            frame.Decrypted = true;
            return frame;
        }

        void SendUpFrame(NetworkStream to, SilkFrame frame)
        {
            lock (_upLock)
            {
                var wire = BuildEncrypted(frame.Opcode, frame.Payload);
                to.Write(wire, 0, wire.Length);
            }
        }

        /// <summary>Builds one encrypted frame with the next count in our own sequence.</summary>
        public byte[] BuildEncrypted(ushort opcode, byte[] payload)
        {
            int plainLen = payload.Length + 4;
            int padded = Silk.FindEncryptedLength(plainLen);
            var plain = new byte[padded];
            BitConverter.GetBytes(opcode).CopyTo(plain, 0);
            plain[2] = _outCounter.Next();
            plain[3] = 0;
            plain[3] = _outCrc.Generate(Blowfish.Slice(plain, 0, plainLen));
            Buffer.BlockCopy(payload, 0, plain, 4, payload.Length);
            var cipher = _outCipher.Encrypt(plain);
            var wire = new byte[cipher.Length + 2];
            BitConverter.GetBytes((ushort)(payload.Length | 0x8000)).CopyTo(wire, 0);
            Buffer.BlockCopy(cipher, 0, wire, 2, cipher.Length);
            return wire;
        }

        // ------------------------------------------------------------------ server to client
        void DrainDown(NetworkStream to)
        {
            while (true)
            {
                byte[] raw;
                lock (_pending)
                {
                    if (_pending.Count < 2) return;
                    int size = _pending[0] | (_pending[1] << 8);
                    bool enc = (size & 0x8000) != 0;
                    int content = size & 0x7FFF;
                    int need = 2 + (enc ? Silk.FindEncryptedLength(content + 4) : 4 + content);
                    if (_pending.Count < need) return;
                    raw = _pending.GetRange(0, need).ToArray();
                    _pending.RemoveRange(0, need);
                }
                var frame = DecodeDown(raw);
                byte[] outBytes = raw;
                if (frame != null && _securedIn && Rewrite != null)
                {
                    var replaced = Rewrite(frame);
                    if (replaced != null && !Same(replaced, frame.Payload))
                    {
                        Program.Log("[" + Label + "] rewrote a server frame 0x" + frame.Opcode.ToString("x4") + " to point the client at us");
                        frame.Payload = replaced;
                        outBytes = BuildEncryptedIn(frame.Opcode, replaced);
                    }
                    else outBytes = BuildEncryptedIn(frame.Opcode, frame.Payload);
                }
                lock (_downLock) to.Write(outBytes, 0, outBytes.Length);
                if (frame != null && OnServerFrame != null)
                {
                    try { OnServerFrame(this, frame); } catch (Exception ex) { Program.Log("[" + Label + "] handler error: " + ex.Message); }
                }
            }
        }

        static bool Same(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }

        /// <summary>Builds one encrypted frame for the client, in the server's own sequence.</summary>
        byte[] BuildEncryptedIn(ushort opcode, byte[] payload)
        {
            int plainLen = payload.Length + 4;
            int padded = Silk.FindEncryptedLength(plainLen);
            var plain = new byte[padded];
            BitConverter.GetBytes(opcode).CopyTo(plain, 0);
            plain[2] = _inCounter.Next();
            plain[3] = 0;
            plain[3] = _inCrc.Generate(Blowfish.Slice(plain, 0, plainLen));
            Buffer.BlockCopy(payload, 0, plain, 4, payload.Length);
            var cipher = _inCipher.Encrypt(plain);
            var wire = new byte[cipher.Length + 2];
            BitConverter.GetBytes((ushort)(payload.Length | 0x8000)).CopyTo(wire, 0);
            Buffer.BlockCopy(cipher, 0, wire, 2, cipher.Length);
            return wire;
        }

        SilkFrame DecodeDown(byte[] raw)
        {
            ushort size = BitConverter.ToUInt16(raw, 0);
            bool enc = (size & 0x8000) != 0;
            int content = size & 0x7FFF;
            var frame = new SilkFrame { Encrypted = enc };
            if (!enc)
            {
                frame.Opcode = BitConverter.ToUInt16(raw, 2);
                frame.Payload = Blowfish.Slice(raw, 6, content);
                if (frame.Opcode == 0x5000 && content >= 25)
                {
                    var setup = Silk.Setup.Parse(frame.Payload);
                    if (setup.Complete) Setup = setup;
                }
                return frame;
            }
            if (!_secured || _outCipher == null) return null;   // encrypted before we know the key: nothing to read yet
            int cipherLen = Silk.FindEncryptedLength(content + 4);
            var plain = _outCipher.Decrypt(Blowfish.Slice(raw, 2, cipherLen));
            frame.Opcode = BitConverter.ToUInt16(plain, 0);
            frame.Payload = Blowfish.Slice(plain, 4, Math.Min(content, plain.Length - 4));
            frame.Decrypted = true;
            if (_securedIn) _inCounter.Next();
            return frame;
        }

        // ------------------------------------------------------------------ the handshake
        void FinishHandshake()
        {
            if (Setup == null || Answer == null || Answer.Length < 8)
            {
                Note = "the handshake went by but the setup or the answer was not seen, so no key";
                Program.Log("[" + Label + "] " + Note);
                return;
            }
            Program.Log("[" + Label + "] handshake: flag 0x" + Setup.Flag.ToString("x2") + " g 0x" + Setup.G.ToString("x8") +
                        " p 0x" + Setup.P.ToString("x8") + " a 0x" + Setup.A.ToString("x8") + " answer " + Program.Hex(Answer));
            // the key work never runs on the forwarding path: the bytes keep moving while this
            // happens on its own thread, because a stall here costs him the login
            var setup = Setup; var answer = Answer;
            var t = new Thread(() => RecoverKey(setup, answer)) { IsBackground = true };
            t.Start();
        }

        void RecoverKey(Silk.Setup setup, byte[] answer)
        {
            var clock = Stopwatch.StartNew();
            var session = Silk.Session.Recover(setup, answer, 4000);
            Program.Log("[" + Label + "] key search took " + clock.ElapsedMilliseconds + " ms, off the forwarding path");
            if (!session.Recovered)
            {
                Note = session.Note;
                Program.Log("[" + Label + "] no key: " + Note);
                return;
            }
            _outCipher = session.Cipher;
            _outCounter = new Sec.Counter(setup.CountSeed);
            _outCrc = new Sec.Checksum(setup.CrcSeed);
            _outCounter.Next();
            _outCounter.Next();
            _secured = true;
            _inCipher = session.Cipher;
            _inCounter = new Sec.Counter(setup.CountSeed);
            _inCrc = new Sec.Checksum(setup.CrcSeed);
            _securedIn = true;
            KeyRecovered = true;
            Ready = true;
            Note = "the key was recovered (" + session.Layout + ")";
            Program.Log("[" + Label + "] " + Note);
            if (OnReady != null) OnReady(this);
        }

        /// <summary>Sends a frame to the real server, once the session can carry it.</summary>
        public bool Send(ushort opcode, byte[] payload)
        {
            if (!_secured || _ss == null) return false;
            var ss = _upStream ?? _ss;
            byte[] wire;
            lock (_upLock) { wire = BuildEncrypted(opcode, payload); }
            try { lock (_upLock) { ss.Write(wire, 0, wire.Length); ss.Flush(); } }
            catch (Exception ex) { Program.Log("[" + Label + "] send failed: " + ex.Message); return false; }
            Program.Log("[" + Label + "] -> we sent 0x" + opcode.ToString("x4") + " " + Program.Hex(payload));
            return true;
        }
    }
}
