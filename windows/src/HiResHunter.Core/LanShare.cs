using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace HiResHunter.Core;

/// <summary>
/// 同じ LAN の Hi-Res Hunter どうしで解析結果をやりとりする（UDP マルチキャスト 239.255.77.77:47877）。
/// 相手を探す手間はなく、届いたものを送り主ごとに分けるだけ。
/// </summary>
public sealed class LanShare : IDisposable
{
    private readonly Guid _id = Guid.NewGuid();
    private readonly string _name;
    private readonly IPEndPoint _group = new(IPAddress.Parse(ShareProtocol.Group), ShareProtocol.Port);
    private UdpClient? _receiver;
    private List<(UdpClient Client, IPEndPoint? Broadcast)> _senders = [];
    private readonly Dictionary<Guid, uint> _lastSeq = [];
    private uint _seq;
    private CancellationTokenSource? _cts;

    public LanShare(string name) => _name = name;

    public Guid Id => _id;
    public bool Sending { get; set; } = true;

    /// <summary>ほかの PC から届いたとき（受信スレッドで呼ぶ）。</summary>
    public event Action<SharePacket>? Received;

    public string? Error { get; private set; }

    public void Start()
    {
        Stop();
        _cts = new CancellationTokenSource();
        var interfaces = LocalInterfaces();
        var addresses = interfaces.Select(i => i.Address).ToList();
        try
        {
            var r = new UdpClient(AddressFamily.InterNetwork);
            r.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            r.Client.Bind(new IPEndPoint(IPAddress.Any, ShareProtocol.Port));
            r.MulticastLoopback = true;
            foreach (var a in addresses)
            {
                try { r.JoinMulticastGroup(_group.Address, a); } catch (SocketException) { }
            }
            if (addresses.Count == 0) r.JoinMulticastGroup(_group.Address);
            _receiver = r;
            _ = ReceiveLoop(r, _cts.Token);
        }
        catch (SocketException e) { Error = "LAN の受信を始められませんでした: " + e.Message; }

        foreach (var (a, broadcast) in interfaces.DefaultIfEmpty((IPAddress.Any, IPAddress.None)))
        {
            try
            {
                var s = new UdpClient(new IPEndPoint(a, 0)) { EnableBroadcast = true };
                s.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 1);
                if (!a.Equals(IPAddress.Any)) s.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, a.GetAddressBytes());
                // Wi-Fi の AP にはマルチキャストを通さないものがあるので、同じ LAN へのブロードキャストでも送る
                _senders.Add((s, broadcast.Equals(IPAddress.None) ? null : new IPEndPoint(broadcast, ShareProtocol.Port)));
            }
            catch (SocketException) { }
        }
    }

    public void Stop()
    {
        _cts?.Cancel();
        _receiver?.Dispose();
        _receiver = null;
        foreach (var s in _senders) s.Client.Dispose();
        _senders = [];
    }

    public void Send(ShareNumbers numbers) => Send(ShareProtocol.Encode(_id, _name, ++_seq, numbers));

    public void Send(double sampleRate, ReadOnlySpan<float> spectrum, ReadOnlySpan<(float X, float Y)> points, float gain) =>
        Send(ShareProtocol.Encode(_id, _name, ++_seq, sampleRate, spectrum, points, gain));

    private void Send(byte[] data)
    {
        if (!Sending) return;
        foreach (var (s, broadcast) in _senders)
        {
            try
            {
                s.Send(data, data.Length, _group);
                if (broadcast != null) s.Send(data, data.Length, broadcast);
            }
            catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
        }
    }

    private async Task ReceiveLoop(UdpClient r, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            UdpReceiveResult res;
            try { res = await r.ReceiveAsync(ct); }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            catch (SocketException) { continue; }
            if (ShareProtocol.Decode(res.Buffer) is not { } p || p.Sender == _id || !IsNew(p)) continue;
            Received?.Invoke(p);
        }
    }

    /// <summary>
    /// マルチキャストとブロードキャストの両方で届くことがあるので、同じ送り主の同じ番号は 1 回だけ通す。
    /// 番号が大きく戻ったとき（相手が開き直した）は受け入れる。
    /// </summary>
    public bool IsNew(SharePacket p)
    {
        if (_lastSeq.TryGetValue(p.Sender, out var last) && p.Sequence <= last && last - p.Sequence < 1000) return false;
        _lastSeq[p.Sender] = p.Sequence;
        return true;
    }

    /// <summary>動いている IPv4 の LAN の口（Wi-Fi・有線）とそのブロードキャストアドレス。ループバックとトンネルは除く。</summary>
    private static List<(IPAddress Address, IPAddress Broadcast)> LocalInterfaces()
    {
        var list = new List<(IPAddress, IPAddress)>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != OperationalStatus.Up || !ni.SupportsMulticast) continue;
            if (ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
            foreach (var u in ni.GetIPProperties().UnicastAddresses)
                if (u.Address.AddressFamily == AddressFamily.InterNetwork)
                {
                    var b = IPAddress.None;
                    if (u.IPv4Mask is { } mask && !mask.Equals(IPAddress.Any))
                    {
                        var ab = u.Address.GetAddressBytes(); var mb = mask.GetAddressBytes();
                        for (int i = 0; i < 4; i++) ab[i] = (byte)(ab[i] | ~mb[i]);
                        b = new IPAddress(ab);
                    }
                    list.Add((u.Address, b));
                }
        }
        return list;
    }

    public void Dispose() => Stop();
}
