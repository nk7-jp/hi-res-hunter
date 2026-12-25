using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using HiResHunter.Core;

namespace HiResHunter.App.Audio;

/// <summary>LAN で見つかった VBAN の流れ。</summary>
public sealed record VbanStream(string Name, string Source, int SampleRate, int Channels, Vban.Format Format)
{
    public string Describe() => $"{Name}（{Source}・{SampleRate / 1000.0:0.0##} kHz・{(Channels == 1 ? "モノラル" : Channels == 2 ? "ステレオ" : $"{Channels} ch")}）";
}

/// <summary>UDP で VBAN の音声パケットを受け取る。届いた流れは <see cref="Streams"/> に並ぶ（5 秒届かなければ消える）。</summary>
public sealed class VbanReceiver : IDisposable
{
    private readonly UdpClient _udp;
    private readonly Thread _thread;
    private readonly ConcurrentDictionary<(string, string), (VbanStream Stream, long Seen)> _seen = new();
    private volatile bool _stop;

    public VbanReceiver(int port = Vban.Port)
    {
        _udp = new UdpClient(AddressFamily.InterNetwork);
        _udp.Client.ReceiveBufferSize = 1 << 20;
        _udp.Client.ReceiveTimeout = 500;
        _udp.Client.Bind(new IPEndPoint(IPAddress.Any, port));
        _thread = new Thread(Loop) { IsBackground = true, Name = "VBAN 受信", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
    }

    /// <summary>受信スレッドから呼ぶ。パケット・見出し・送り元。</summary>
    public event Action<byte[], Vban.Header, string>? Packet;

    public IReadOnlyList<VbanStream> Streams
    {
        get
        {
            long now = Environment.TickCount64;
            return _seen.Values.Where(v => now - v.Seen < 5000).Select(v => v.Stream).OrderBy(s => s.Name).ThenBy(s => s.Source).ToList();
        }
    }

    private void Loop()
    {
        var from = new IPEndPoint(IPAddress.Any, 0);
        while (!_stop)
        {
            byte[] data;
            try { data = _udp.Receive(ref from); }
            catch (SocketException) { continue; }
            catch (ObjectDisposedException) { return; }
            if (!Vban.TryParse(data, out var h)) continue;
            string src = from.Address.ToString();
            var key = (h.StreamName, src);
            if (!_seen.TryGetValue(key, out var old) || old.Stream.SampleRate != h.SampleRate || old.Stream.Channels != h.Channels || old.Stream.Format != h.Format
                || Environment.TickCount64 - old.Seen > 1000)
                _seen[key] = (new VbanStream(h.StreamName, src, h.SampleRate, h.Channels, h.Format), Environment.TickCount64);
            Packet?.Invoke(data, h, src);
        }
    }

    public void Dispose()
    {
        _stop = true;
        _udp.Dispose();
        _thread.Join(1000);
    }
}

/// <summary>左右の float を VBAN にして、決めた宛先へ UDP で送る。</summary>
public sealed class VbanSender : IDisposable
{
    private readonly Socket _socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    private readonly IPEndPoint _to;
    private readonly VbanPacketizer _packetizer;
    private readonly Action<ReadOnlyMemory<byte>> _send;

    public VbanSender(string host, string streamName, int sampleRate, Vban.Format format = Vban.Format.Int24, int port = Vban.Port)
    {
        if (!IPAddress.TryParse(host.Trim(), out var ip))
            ip = Dns.GetHostAddresses(host.Trim()).FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork)
                 ?? throw new ArgumentException($"宛先が見つかりません: {host}");
        _to = new IPEndPoint(ip, port);
        if (ip.Equals(IPAddress.Broadcast) || ip.GetAddressBytes()[3] == 255) _socket.EnableBroadcast = true;
        _socket.Blocking = false;
        _packetizer = new VbanPacketizer(streamName, sampleRate, format);
        _send = m =>
        {
            try { _socket.SendTo(m.Span, SocketFlags.None, _to); }
            catch (SocketException) { Dropped++; } // 送り先が一時的に受けられないなど。音を止めない
        };
    }

    public string Target => _to.Address.ToString();
    public long Dropped { get; private set; }

    public void Write(ReadOnlySpan<float> left, ReadOnlySpan<float> right) => _packetizer.Write(left, right, _send);

    public void Dispose() => _socket.Dispose();
}

/// <summary>
/// UDP 6980 番は 1 つのアプリで 1 回しか開けないので、ミキサーと「LAN音声」で 1 つの受け取りを共有する。
/// 使う側が <see cref="Subscribe"/> している間だけ開いている。
/// </summary>
public static class VbanHub
{
    private static readonly Lock Gate = new();
    private static VbanReceiver? _receiver;
    private static int _users;

    public static string? Error { get; private set; }
    public static IReadOnlyList<VbanStream> Streams { get { lock (Gate) return _receiver?.Streams ?? []; } }

    /// <summary>届いたパケットを受け取る。開けなければ null（理由は <see cref="Error"/>）。返したものを Dispose すると外れる。</summary>
    public static IDisposable? Subscribe(Action<byte[], Vban.Header, string> onPacket)
    {
        lock (Gate)
        {
            if (_receiver == null)
            {
                try { _receiver = new VbanReceiver(); Error = null; }
                catch (SocketException e)
                {
                    Error = $"LAN の受け取り（UDP {Vban.Port}）を開けませんでした。VoiceMeeter の VBAN がオンになっていませんか？（{e.Message}）";
                    return null;
                }
            }
            _users++;
            _receiver.Packet += onPacket;
            return new Subscription(onPacket);
        }
    }

    private sealed class Subscription(Action<byte[], Vban.Header, string> onPacket) : IDisposable
    {
        private bool _done;

        public void Dispose()
        {
            lock (Gate)
            {
                if (_done || _receiver == null) return;
                _done = true;
                _receiver.Packet -= onPacket;
                if (--_users > 0) return;
                _receiver.Dispose();
                _receiver = null;
            }
        }
    }
}
