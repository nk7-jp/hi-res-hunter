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
    private List<UdpClient> _senders = [];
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
        var addresses = LocalAddresses();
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

        foreach (var a in addresses.DefaultIfEmpty(IPAddress.Any))
        {
            try
            {
                var s = new UdpClient(new IPEndPoint(a, 0));
                s.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 1);
                if (!a.Equals(IPAddress.Any)) s.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, a.GetAddressBytes());
                _senders.Add(s);
            }
            catch (SocketException) { }
        }
    }

    public void Stop()
    {
        _cts?.Cancel();
        _receiver?.Dispose();
        _receiver = null;
        foreach (var s in _senders) s.Dispose();
        _senders = [];
    }

    public void Send(ShareNumbers numbers) => Send(ShareProtocol.Encode(_id, _name, ++_seq, numbers));

    public void Send(double sampleRate, ReadOnlySpan<float> spectrum, ReadOnlySpan<(float X, float Y)> points, float gain) =>
        Send(ShareProtocol.Encode(_id, _name, ++_seq, sampleRate, spectrum, points, gain));

    private void Send(byte[] data)
    {
        if (!Sending) return;
        foreach (var s in _senders)
        {
            try { s.Send(data, data.Length, _group); }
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
            if (ShareProtocol.Decode(res.Buffer) is { } p && p.Sender != _id) Received?.Invoke(p);
        }
    }

    /// <summary>動いている IPv4 の LAN の口（Wi-Fi・有線）。ループバックとトンネルは除く。</summary>
    private static List<IPAddress> LocalAddresses()
    {
        var list = new List<IPAddress>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != OperationalStatus.Up || !ni.SupportsMulticast) continue;
            if (ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
            foreach (var u in ni.GetIPProperties().UnicastAddresses)
                if (u.Address.AddressFamily == AddressFamily.InterNetwork) list.Add(u.Address);
        }
        return list;
    }

    public void Dispose() => Stop();
}
