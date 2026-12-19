# esro-etw.ps1 - real-time packet capture through ETW.
#
# The Windows NDIS packet capture provider hands out the packets themselves as ETW events.
# pktmon is a wrapper around that provider; here the bot subscribes to it directly, in its own
# process, so packets arrive as they happen instead of in two-second files. Nothing is
# installed, no driver of ours is loaded, and the game process is never opened.
#
# The event payload layout is not documented, so this does not assume one: it looks for the
# start of an IPv4/TCP packet inside each event and hands every candidate to the same parser
# the file path uses. A candidate only counts when the address and port match the client's
# own connection, so a wrong guess is ignored rather than misread.

$script:EsroEtwSource = @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class EsroEtw {
  public const string ProviderGuid = "2ed6006e-4729-4609-b423-3ee7bcd678ef";
  const uint EVENT_CONTROL_CODE_ENABLE_PROVIDER = 1;
  const uint PROCESS_TRACE_MODE_REAL_TIME = 0x00000100;
  const uint PROCESS_TRACE_MODE_EVENT_RECORD = 0x10000000;
  const uint EVENT_TRACE_CONTROL_STOP = 1;

  [StructLayout(LayoutKind.Sequential)]
  struct EVENT_TRACE_HEADER {
    public ushort Size;
    public ushort FieldTypeFlags;
    public uint Version;
    public uint ThreadId;
    public uint ProcessId;
    public long TimeStamp;
    public Guid ProviderId;
    public uint KernelTime;
    public uint UserTime;
    public uint ClientContext;
    public uint Flags;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct EVENT_RECORD {
    public EVENT_TRACE_HEADER EventHeader;
    public uint BufferContext;
    public ushort ExtendedDataCount;
    public ushort UserDataLength;
    public IntPtr ExtendedData;
    public IntPtr UserContext;
    public IntPtr UserData;
  }

  // The same 96 bytes as EVENT_TRACE, written as twelve 64-bit fields so nothing inside the
  // structure needs marshaling.
  [StructLayout(LayoutKind.Sequential)]
  struct EVENT_TRACE_BLOB {
    public long A, B, C, D, E, F, G, H, I, J, K, L;
  }

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct EVENT_TRACE_LOGFILE {
    public string LogFileName;
    public string LoggerName;
    public long CurrentTime;
    public uint BuffersRead;
    public uint ProcessTraceMode;
    public EVENT_TRACE_BLOB CurrentEvent;   // 96 bytes inline; a marshaled array inside a
                                            // struct passed by reference is not safe here
    public IntPtr LogfileHeader;
    public IntPtr BufferCallback;
    public uint BufferSize;
    public uint Filled;
    public uint EventsLost;
    public uint Align;                 // the pointer after EventsLost is 8-aligned
    public IntPtr EventTraceProperties;
    public IntPtr Context;
    public IntPtr EventCallback;       // this field was missing, which put the record callback
    public IntPtr EventRecordCallback; // in the wrong slot and crashed OpenTrace
  }

  [StructLayout(LayoutKind.Sequential)]
  struct WNODE_HEADER {
    public uint BufferSize;
    public uint ProviderId;
    public ulong HistoricalContext;
    public long TimeStamp;
    public Guid Guid;
    public uint ClientContext;
    public uint Flags;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct EVENT_TRACE_PROPERTIES {
    public WNODE_HEADER Wnode;
    public uint BufferSize;
    public uint MinimumBuffers;
    public uint MaximumBuffers;
    public uint MaximumFileSize;
    public uint LogFileMode;
    public uint FlushTimer;
    public uint EnableFlags;
    public int AgeLimit;
    public uint NumberOfBuffers;
    public uint FreeBuffers;
    public uint EventsLost;
    public uint BuffersWritten;
    public uint LogBuffersLost;
    public uint RealTimeBuffersLost;
    public IntPtr LoggerThreadId;
    public uint LogFileNameOffset;
    public uint LoggerNameOffset;
  }

  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern uint StartTrace(out long sessionHandle, string sessionName, IntPtr properties);

  [DllImport("advapi32.dll", SetLastError = true)]
  static extern uint EnableTraceEx2(long sessionHandle, ref Guid providerId, uint controlCode,
    byte level, long matchAnyKeyword, long matchAllKeywords, uint timeout, IntPtr enableParameters);

  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern uint ControlTrace(long sessionHandle, string sessionName, IntPtr properties, uint controlCode);

  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern ulong OpenTrace(ref EVENT_TRACE_LOGFILE logfile);

  [DllImport("advapi32.dll", SetLastError = true)]
  static extern uint ProcessTrace(ulong[] handles, uint count, IntPtr start, IntPtr end);

  [DllImport("advapi32.dll", SetLastError = true)]
  static extern uint CloseTrace(ulong handle);

  delegate void EventRecordCallbackDelegate(IntPtr record);

  public long Events, Packets, Bytes, Bad;
  public string Error = "";
  public bool Running;
  public int LastPayload;
  public int LastOffset = -1;
  public string LastHex = "";

  static EsroEtw active;
  static EventRecordCallbackDelegate callbackKeepAlive;
  long session;
  ulong trace;
  Thread thread;
  readonly string sessionName;
  readonly string localIp; readonly int localPort; readonly string remoteIp; readonly int remotePort;

  public EsroEtw(string name, string lip, int lport, string rip, int rport) {
    sessionName = name;
    localIp = Plain(lip); localPort = lport; remoteIp = Plain(rip); remotePort = rport;
  }

  // A socket may report an IPv4 address in its IPv6-mapped form; the packet headers carry
  // plain IPv4, so both sides have to be compared in the same shape.
  static string Plain(string ip) {
    if (ip == null) return "";
    if (ip.StartsWith("::ffff:")) return ip.Substring(7);
    return ip;
  }

  public void Start() {
    active = this;
    var props = new EVENT_TRACE_PROPERTIES();
    props.Wnode.BufferSize = (uint)Marshal.SizeOf(typeof(EVENT_TRACE_PROPERTIES)) + 1024;
    props.Wnode.Flags = 0x00020000;      // WNODE_FLAG_TRACED_GUID
    props.Wnode.ClientContext = 1;       // clock type: performance counter
    props.BufferSize = 64;               // KB
    props.MinimumBuffers = 16;
    props.MaximumBuffers = 32;
    props.FlushTimer = 1;                // seconds; real-time sessions deliver continuously
    props.LogFileMode = 0x00000100 | 0x00000200 | 0x02000000; // real time | append? -> real time + event record
    int size = (int)props.Wnode.BufferSize;
    IntPtr buffer = Marshal.AllocHGlobal(size);
    try {
      for (int i = 0; i < size; i++) Marshal.WriteByte(buffer, i, 0);
      Marshal.StructureToPtr(props, buffer, false);
      // logger name goes after the properties structure
      int nameOffset = Marshal.SizeOf(typeof(EVENT_TRACE_PROPERTIES));
      byte[] nameBytes = Encoding.Unicode.GetBytes(sessionName + "\0");
      for (int i = 0; i < nameBytes.Length; i++) Marshal.WriteByte(buffer, nameOffset + i, nameBytes[i]);
      var p2 = (EVENT_TRACE_PROPERTIES)Marshal.PtrToStructure(buffer, typeof(EVENT_TRACE_PROPERTIES));
      p2.LoggerNameOffset = (uint)nameOffset;
      Marshal.StructureToPtr(p2, buffer, false);

      ControlTrace(0, sessionName, buffer, EVENT_TRACE_CONTROL_STOP);   // clear a stale session
      uint rc = StartTrace(out session, sessionName, buffer);
      if (rc != 0) { Error = "StartTrace failed with " + rc; return; }

      Guid provider = new Guid(ProviderGuid);
      rc = EnableTraceEx2(session, ref provider, EVENT_CONTROL_CODE_ENABLE_PROVIDER, 5, 0, 0, 0, IntPtr.Zero);
      if (rc != 0) { Error = "EnableTraceEx2 failed with " + rc; return; }
    } finally {
      Marshal.FreeHGlobal(buffer);
    }

    var logfile = new EVENT_TRACE_LOGFILE();
    logfile.LoggerName = sessionName;
    logfile.ProcessTraceMode = PROCESS_TRACE_MODE_REAL_TIME | PROCESS_TRACE_MODE_EVENT_RECORD;
    callbackKeepAlive = new EventRecordCallbackDelegate(OnRecord);
    logfile.EventRecordCallback = Marshal.GetFunctionPointerForDelegate(callbackKeepAlive);

    trace = OpenTrace(ref logfile);
    if (trace == ulong.MaxValue || trace == 0) {
      Error = "OpenTrace failed with " + Marshal.GetLastWin32Error();
      return;
    }
    Running = true;
    thread = new Thread(Loop);
    thread.IsBackground = true;
    thread.Start();
  }

  void Loop() {
    ulong[] handles = new ulong[] { trace };
    uint rc = ProcessTrace(handles, 1, IntPtr.Zero, IntPtr.Zero);
    if (rc != 0 && rc != 1223) Error = "ProcessTrace returned " + rc;
    Running = false;
  }

  static void OnRecord(IntPtr ptr) {
    EsroEtw self = active;
    if (self == null || ptr == IntPtr.Zero) return;
    try {
      EVENT_RECORD rec = (EVENT_RECORD)Marshal.PtrToStructure(ptr, typeof(EVENT_RECORD));
      self.Events++;
      int len = rec.UserDataLength;
      self.LastPayload = len;
      if (len <= 0 || len > 65535 || rec.UserData == IntPtr.Zero) return;
      byte[] buf = new byte[len];
      Marshal.Copy(rec.UserData, buf, 0, len);
      self.Scan(buf, len);
    } catch (Exception e) {
      self.Bad++;
      if (self.Error.Length == 0) self.Error = "record: " + e.Message;
    }
  }

  // Find the start of an IPv4/TCP packet inside the event payload and hand it on.
  void Scan(byte[] b, int n) {
    for (int i = 0; i + 20 <= n; i++) {
      if ((b[i] >> 4) != 4) continue;
      int ihl = (b[i] & 0x0f) * 4;
      if (ihl < 20 || i + ihl + 20 > n) continue;
      if (b[i + 9] != 6) continue;
      int total = (b[i + 2] << 8) | b[i + 3];
      if (total < ihl + 20 || i + total > n) continue;
      string src = b[i + 12] + "." + b[i + 13] + "." + b[i + 14] + "." + b[i + 15];
      string dst = b[i + 16] + "." + b[i + 17] + "." + b[i + 18] + "." + b[i + 19];
      int sport = (b[i + ihl] << 8) | b[i + ihl + 1];
      int dport = (b[i + ihl + 2] << 8) | b[i + ihl + 3];
      bool match = (src == localIp && dst == remoteIp && sport == localPort && dport == remotePort)
                || (dst == localIp && src == remoteIp && dport == localPort && sport == remotePort);
      if (!match) continue;
      LastOffset = i;
      Packets++;
      if (LastHex.Length == 0) {
        var sb = new StringBuilder();
        for (int k = 0; k < total && k < 96; k++) sb.Append(b[i + k].ToString("x2"));
        LastHex = sb.ToString();
      }
      Bytes += total;
      byte[] slice = new byte[total];
      Buffer.BlockCopy(b, i, slice, 0, total);
      EsroNet.FeedEtwPacket(slice, total);
      i += total - 1;
    }
  }

  public void Stop() {
    try {
      Running = false;
      if (trace != 0 && trace != ulong.MaxValue) CloseTrace(trace);
    } catch { }
    try {
      int size = Marshal.SizeOf(typeof(EVENT_TRACE_PROPERTIES)) + 1024;
      IntPtr buffer = Marshal.AllocHGlobal(size);
      for (int i = 0; i < size; i++) Marshal.WriteByte(buffer, i, 0);
      var props = new EVENT_TRACE_PROPERTIES();
      props.Wnode.BufferSize = (uint)size;
      props.Wnode.Flags = 0x00020000;
      Marshal.StructureToPtr(props, buffer, false);
      int nameOffset = Marshal.SizeOf(typeof(EVENT_TRACE_PROPERTIES));
      byte[] nameBytes = Encoding.Unicode.GetBytes(sessionName + "\0");
      for (int i = 0; i < nameBytes.Length; i++) Marshal.WriteByte(buffer, nameOffset + i, nameBytes[i]);
      var p2 = (EVENT_TRACE_PROPERTIES)Marshal.PtrToStructure(buffer, typeof(EVENT_TRACE_PROPERTIES));
      p2.LoggerNameOffset = (uint)nameOffset;
      Marshal.StructureToPtr(p2, buffer, false);
      ControlTrace(session, sessionName, buffer, EVENT_TRACE_CONTROL_STOP);
      Marshal.FreeHGlobal(buffer);
    } catch { }
    trace = 0;
  }

  public string Status() {
    return "etw: " + Events + " events, " + Packets + " packets (" + Bytes + " bytes)" +
      (Bad > 0 ? ", " + Bad + " bad records" : "") +
      (Error.Length > 0 ? ", " + Error : "");
  }
}
'@
