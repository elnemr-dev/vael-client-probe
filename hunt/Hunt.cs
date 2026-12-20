using System;
using System.Collections.Generic;
using System.Linq;

namespace EsroHunt
{
    /// <summary>
    /// The hunt, on the wire: pick a target from what the server broadcasts, ask for it, hit it,
    /// and treat the exp frame for that id as the kill. Nothing here reads the game's memory or
    /// moves the mouse; it only adds frames to the session the client already has.
    /// </summary>
    class Hunt
    {
        class Entity
        {
            public uint Id;
            public int Region, X, Y;
            public DateTime LastSeen;
        }

        readonly Hop _hop;
        readonly Dictionary<uint, Entity> _entities = new Dictionary<uint, Entity>();
        readonly List<uint> _skillCandidates = new List<uint>();
        readonly Dictionary<uint, int> _killsBySkill = new Dictionary<uint, int>();

        public uint MyId;
        public uint Target;
        public bool WorldReady;
        public int Kills, Attacks, TargetsPicked;
        public string LastNote = "";

        DateTime _targetSetAt, _lastHit;
        int _hits;
        bool _confirmed;
        int _skillIndex;

        public Hunt(Hop hop)
        {
            _hop = hop;
            hop.OnServerFrame += OnFrame;
        }

        public uint Skill
        {
            get
            {
                if (_skillCandidates.Count == 0) return 0;
                return _skillCandidates[_skillIndex % _skillCandidates.Count];
            }
        }

        static uint U32(byte[] b, int o)
        {
            if (b == null || b.Length < o + 4) return 0;
            return (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24));
        }

        void OnFrame(Hop hop, SilkFrame f)
        {
            switch (f.Opcode)
            {
                case 0xb021:   // an entity moved: id, kind, region, x, y
                    {
                        uint id = U32(f.Payload, 2);
                        if (id == 0) return;
                        Entity e;
                        if (!_entities.TryGetValue(id, out e)) { e = new Entity { Id = id }; _entities[id] = e; }
                        e.LastSeen = DateTime.Now;
                        if (f.Payload.Length >= 13)
                        {
                            e.Region = f.Payload[7] | (f.Payload[8] << 8);
                            e.X = (short)(f.Payload[9] | (f.Payload[10] << 8));
                            e.Y = (short)(f.Payload[11] | (f.Payload[12] << 8));
                        }
                        break;
                    }
                case 0xb070:   // the server announcing a cast: the caster is ours to learn
                    {
                        uint caster = U32(f.Payload, 7);
                        if (caster != 0 && MyId == 0)
                        {
                            MyId = caster;
                            WorldReady = true;
                            Program.Log("we learned our own entity id from the server's cast frame: " + MyId + " - we are in the world");
                        }
                        break;
                    }
                case 0xb045:   // our target request was answered
                    {
                        uint id = U32(f.Payload, 1);
                        if (id == Target) { _confirmed = true; Program.Log("target " + id + " confirmed by the server"); }
                        break;
                    }
                case 0x3056:   // exp for an entity: that entity died
                    {
                        uint id = U32(f.Payload, 0);
                        uint exp = U32(f.Payload, 4);
                        if (id == Target)
                        {
                            Kills++;
                            var skill = Skill;
                            _killsBySkill[skill] = (_killsBySkill.ContainsKey(skill) ? _killsBySkill[skill] : 0) + 1;
                            Program.Log("KILL: entity " + id + " died, exp " + exp + ", killed with skill " + skill +
                                        " (" + Kills + " kills so far)");
                            Target = 0; _confirmed = false; _hits = 0;
                        }
                        break;
                    }
                case 0x3012:
                    WorldReady = true;
                    Program.Log("the client told the server it is ready; the world is up");
                    break;
                case 0x34a5:
                case 0x3013:
                case 0x3019:
                    HarvestSkills(f.Payload);
                    break;
            }
        }

        /// <summary>
        /// The character data the server sends at login carries the skill ids. They are read from
        /// there rather than written into the code, because they differ between servers.
        /// </summary>
        void HarvestSkills(byte[] p)
        {
            if (p == null) return;
            for (int i = 0; i + 4 <= p.Length; i += 1)
            {
                uint v = U32(p, i);
                if (v < 10000 || v > 12000) continue;
                if (_skillCandidates.Contains(v)) continue;
                if (_skillCandidates.Count >= 12) return;
                _skillCandidates.Add(v);
            }
            if (_skillCandidates.Count > 0)
                Program.Log("skill ids found in the character data: " + string.Join(", ", _skillCandidates.Select(x => x.ToString()).ToArray()));
        }

        Entity PickTarget()
        {
            var now = DateTime.Now;
            Entity best = null;
            double bestDist = double.MaxValue;
            foreach (var e in _entities.Values)
            {
                if (e.Id == MyId) continue;
                if ((now - e.LastSeen).TotalSeconds > 10) continue;
                double dx = e.X - OwnX, dy = e.Y - OwnY;
                double d = dx * dx + dy * dy;
                if (d < bestDist) { bestDist = d; best = e; }
            }
            return best;
        }

        int OwnX, OwnY;

        /// <summary>Called a few times a second by the program.</summary>
        public void Tick()
        {
            if (!WorldReady || !_hop.Ready) return;

            // our own position, so the nearest monster is really the nearest
            Entity me;
            if (MyId != 0 && _entities.TryGetValue(MyId, out me)) { OwnX = me.X; OwnY = me.Y; }

            if (Target == 0)
            {
                var e = PickTarget();
                if (e == null) return;
                if (Skill == 0) { LastNote = "no skill id has been read from the character data yet"; return; }
                Target = e.Id;
                _targetSetAt = DateTime.Now;
                _confirmed = false;
                _hits = 0;
                TargetsPicked++;
                _hop.Send(0x7045, BitConverter.GetBytes(Target));
                return;
            }

            // the target has been gone too long, or the server never confirmed it
            if (!_confirmed && (DateTime.Now - _targetSetAt).TotalSeconds > 2)
            {
                Program.Log("no answer for target " + Target + ", dropping it");
                Target = 0;
                return;
            }
            if ((DateTime.Now - _targetSetAt).TotalSeconds > 20)
            {
                Program.Log("target " + Target + " has taken too long, dropping it");
                Target = 0;
                return;
            }

            if (_confirmed && _hits < 2 && (DateTime.Now - _lastHit).TotalMilliseconds >= 600)
            {
                var payload = new byte[11];
                payload[0] = 0x01;
                payload[1] = 0x04;
                BitConverter.GetBytes(Skill).CopyTo(payload, 2);
                payload[6] = 0x01;
                BitConverter.GetBytes(Target).CopyTo(payload, 7);
                if (_hop.Send(0x7074, payload))
                {
                    _hits++;
                    _lastHit = DateTime.Now;
                    Attacks++;
                }
            }
            // after two hits with no kill, try the next skill id we know about
            if (_confirmed && _hits >= 2 && (DateTime.Now - _lastHit).TotalSeconds > 3)
            {
                if (_skillCandidates.Count > 1)
                {
                    _skillIndex++;
                    Program.Log("no kill with skill " + Skill + ", switching to the next skill id");
                }
                Target = 0;
            }
        }

        public string Summary()
        {
            return "targets picked " + TargetsPicked + ", attacks sent " + Attacks + ", kills " + Kills +
                   (MyId != 0 ? ", our entity id " + MyId : "") +
                   (_skillCandidates.Count > 0 ? ", skills " + string.Join("/", _skillCandidates.Take(4).Select(x => x.ToString()).ToArray()) : "");
        }
    }
}
