using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;

namespace EsroHunt
{
    /// <summary>
    /// The part of the login that runs on frames instead of clicks. It waits for what the server
    /// actually sent, in order, and stops with one plain sentence when something does not arrive or
    /// a setting is missing. It never guesses a frame and never falls back to clicking.
    /// </summary>
    public class Chain
    {
        public enum State { WaitServerList, WaitCharList, WaitAck, Done, Stopped }

        readonly Settings _s;
        readonly Func<string, bool> _send;      // writes one hook command, true when it was written
        readonly Action<string> _log;
        readonly List<string> _sent = new List<string>();

        public State Current { get; private set; }
        public string StopReason { get; private set; }
        public List<string> Sent { get { return _sent; } }

        int _waited;
        const int ServerListTimeout = 20000;
        const int CharListTimeout = 15000;
        const int AckTimeout = 15000;

        static readonly Regex OpLine = new Regex(@"\b(recv|send)\b.*\bop=0x([0-9a-fA-F]{4})\b", RegexOptions.Compiled);

        public Chain(Settings s, Func<string, bool> send, Action<string> log)
        {
            _s = s; _send = send; _log = log;
            Current = State.WaitServerList;
        }

        public void Start()
        {
            _log("chain: waiting for the server list (0xa288) from the server, " + ServerListTimeout + " ms");
        }

        /// <summary>One line of the hook's own log, exactly as the hook wrote it.</summary>
        public void OnHookLine(string line)
        {
            if (Current == State.Done || Current == State.Stopped) return;
            var m = OpLine.Match(line);
            if (!m.Success) return;
            bool inbound = m.Groups[1].Value == "recv";
            int op = Convert.ToInt32(m.Groups[2].Value, 16);
            if (!inbound) return;

            if (Current == State.WaitServerList && op == 0xa288)
            {
                _waited = 0;
                if (string.IsNullOrEmpty(_s.SelectFrame1))
                {
                    Stop("no select frame is set - I am not clicking. Put the select frame in Settings and start again.");
                    return;
                }
                if (!_send(_s.SelectFrame1)) { Stop("the select frame could not be handed to the hook; nothing was sent"); return; }
                _sent.Add(_s.SelectFrame1);
                _log("chain: server list arrived, select frame sent: " + _s.SelectFrame1);
                if (!string.IsNullOrEmpty(_s.SelectFrame2))
                {
                    if (!_send(_s.SelectFrame2)) { Stop("the second select frame could not be handed to the hook"); return; }
                    _sent.Add(_s.SelectFrame2);
                    _log("chain: second select frame sent: " + _s.SelectFrame2);
                }
                Current = State.WaitCharList;
                _log("chain: waiting for the character list (0xa101), " + CharListTimeout + " ms");
                return;
            }

            if (Current == State.WaitCharList && op == 0xa101)
            {
                _waited = 0;
                if (string.IsNullOrEmpty(_s.CharacterFrame))
                {
                    Stop("no character frame is set - I am not guessing one. Put it in Settings and start again.");
                    return;
                }
                if (!_send(_s.CharacterFrame)) { Stop("the character frame could not be handed to the hook; nothing was sent"); return; }
                _sent.Add(_s.CharacterFrame);
                _log("chain: character list arrived, character frame sent: " + _s.CharacterFrame);
                if (!string.IsNullOrEmpty(_s.EnterFrame))
                {
                    if (!_send(_s.EnterFrame)) { Stop("the enter-world frame could not be handed to the hook"); return; }
                    _sent.Add(_s.EnterFrame);
                    _log("chain: enter-world frame sent: " + _s.EnterFrame);
                }
                else _log("chain: no enter-world frame is set, so the character frame was the last thing sent");
                Current = State.WaitAck;
                _log("chain: waiting for the server's answer (0xa300 or 0xa323), " + AckTimeout + " ms");
                return;
            }

            if (Current == State.WaitAck && (op == 0xa300 || op == 0xa323))
            {
                Current = State.Done;
                _log("chain: the server accepted the character (op=0x" + op.ToString("x4") + "). The chain is finished.");
            }
        }

        /// <summary>Time passing, in milliseconds, so a missing answer ends in a sentence not a hang.</summary>
        public void Tick(int ms)
        {
            if (Current == State.Done || Current == State.Stopped) return;
            _waited += ms;
            if (Current == State.WaitServerList && _waited >= ServerListTimeout)
                Stop("the server list never arrived within " + ServerListTimeout + " ms; nothing was sent");
            else if (Current == State.WaitCharList && _waited >= CharListTimeout)
                Stop("the character list never arrived within " + CharListTimeout + " ms after the select frame");
            else if (Current == State.WaitAck && _waited >= AckTimeout)
                Stop("the server never answered the character with 0xa300 or 0xa323 within " + AckTimeout + " ms");
        }

        void Stop(string why)
        {
            Current = State.Stopped;
            StopReason = why;
            _log("chain: stopped - " + why);
        }
    }
}
