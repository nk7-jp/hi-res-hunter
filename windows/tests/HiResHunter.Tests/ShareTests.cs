using HiResHunter.Core;
using Xunit;

public class ShareTests
{
    [Fact]
    public void NumbersRoundTrip()
    {
        var id = Guid.NewGuid();
        var n = new ShareNumbers(96000, "96.0 kHz · 32 bit float · ステレオ", new ChannelLevels(0.5f, 0.2f, 0.6f, 0.9f, 1.1f, 3),
            new ChannelLevels(0.4f, 0.1f, 0.5f, 0.8f, 0.9f, 0), new LoudnessValues(-14.2, -15.1, -16.3, 6.5, -9.8, double.NegativeInfinity),
            new StereoValues(0.8f, 0.2f, 0.19f, 0.18f, 0.05f), -1.5f);
        var p = ShareProtocol.Decode(ShareProtocol.Encode(id, "w1", 7, n))!;
        Assert.Equal(id, p.Sender);
        Assert.Equal("w1", p.Name);
        Assert.Equal(7u, p.Sequence);
        var r = p.Numbers!;
        Assert.Equal(n.Format, r.Format);
        Assert.Equal(n.Left, r.Left);
        Assert.Equal(3, r.Left.Clips);
        Assert.Equal(-16.3, r.Loudness.Integrated, 4);
        Assert.True(double.IsNegativeInfinity(r.Loudness.MaxShortTerm));
        Assert.Equal(n.Stereo, r.Stereo);
    }

    [Fact]
    public void GraphRoundTripAndSizeLimit()
    {
        var spectrum = new float[32768]; // 192 kHz の FFT
        Array.Fill(spectrum, -90f);
        spectrum[1000] = -3.2f;
        var points = Enumerable.Range(0, 1024).Select(i => (MathF.Sin(i), MathF.Cos(i))).ToArray();
        var data = ShareProtocol.Encode(Guid.NewGuid(), "Mac", 1, 192000, spectrum, points, 4);
        Assert.True(data.Length < 20_000, $"{data.Length} bytes");
        var g = ShareProtocol.Decode(data)!.Graph!;
        Assert.Equal(ShareProtocol.MaxBins, g.Spectrum.Length);
        Assert.Equal(16384, g.FftSize);
        Assert.Equal(-3.0f, g.Spectrum[250], 1); // 4 ビンずつまとめて最大を取る。0.5 dB 刻み
        Assert.Equal(-90f, g.Spectrum[0], 1);
        Assert.Equal(ShareProtocol.MaxPoints, g.Points.Length);
        Assert.Equal(4, g.ScopeGain);
    }

    [Fact]
    public void SilenceStaysSilentAndJunkIsIgnored()
    {
        Assert.Equal(-200f, ShareProtocol.ByteToDb(ShareProtocol.DbToByte(float.NegativeInfinity)));
        Assert.Equal(0f, ShareProtocol.ByteToDb(ShareProtocol.DbToByte(3f)));
        Assert.Null(ShareProtocol.Decode([1, 2, 3, 4, 5]));
        Assert.Null(ShareProtocol.Decode(ShareProtocol.Encode(Guid.NewGuid(), "x", 1, 48000, new float[16], [], 1)[..20]));
    }

    [Fact]
    public async Task TwoAppsOnOneMachineSeeEachOther()
    {
        using var a = new LanShare("A");
        using var b = new LanShare("B");
        a.Start();
        b.Start();
        var got = new TaskCompletionSource<SharePacket>();
        b.Received += p => got.TrySetResult(p);
        var spectrum = new float[8];
        for (int i = 0; i < 20 && !got.Task.IsCompleted; i++)
        {
            a.Send(48000, spectrum, [], 1);
            await Task.WhenAny(got.Task, Task.Delay(100));
        }
        if (!got.Task.IsCompleted) return; // マルチキャストの使えない環境（一部の CI）では確かめない
        var packet = await got.Task;
        Assert.Equal("A", packet.Name);
        Assert.Equal(a.Id, packet.Sender);
    }
}

public class RemoteSourceTests
{
    [Fact]
    public void BuildsGraphsAndRadarFromPackets()
    {
        var id = Guid.NewGuid();
        var remote = new HiResHunter.App.Audio.RemoteSource(id, "w1");
        var spectrum = new float[8192];
        Array.Fill(spectrum, -80f);
        var g = ShareProtocol.Decode(ShareProtocol.Encode(id, "w1", 1, 48000, spectrum, [(0.1f, 0.2f)], 2))!;
        Assert.True(remote.Accept(g, 60));
        Assert.False(remote.Accept(g, 60)); // 同じものが重ねて届いても 1 回だけ
        var n = new ShareNumbers(48000, "48.0 kHz", default, default, LoudnessValues.Empty with { Momentary = -20, ShortTerm = -21 }, default, -3);
        Assert.True(remote.Accept(ShareProtocol.Decode(ShareProtocol.Encode(id, "w1", 2, n))!, 60));
        remote.Read(f =>
        {
            Assert.Equal(8192, f.Spectrum.Length);
            Assert.Equal(16384, f.FftSize);
            Assert.Equal(f.SpectrogramWidth * f.SpectrogramHeight, f.Spectrogram.Length);
            Assert.Single(f.Points);
        });
        Assert.Equal(1, remote.Radar.Head);
        Assert.Equal(17, remote.Radar.Plr(0), 1);
        Assert.Equal("48.0 kHz", remote.Format);
    }
}

public class VbanNetTests
{
    [Fact]
    public async Task SenderReachesReceiverOverUdp()
    {
        using var rx = new HiResHunter.App.Audio.VbanReceiver(47900);
        var got = new System.Collections.Concurrent.ConcurrentQueue<(HiResHunter.Core.Vban.Header H, string Src)>();
        rx.Packet += (_, h, src) => got.Enqueue((h, src));
        using var tx = new HiResHunter.App.Audio.VbanSender("127.0.0.1", "Test", 48000, port: 47900);
        var buf = new float[1024];
        tx.Write(buf, buf);
        for (int i = 0; i < 150 && got.Count < 4; i++) await Task.Delay(20);
        Assert.True(got.Count >= 4);
        Assert.True(got.TryPeek(out var first));
        Assert.Equal("Test", first.H.StreamName);
        Assert.Equal("127.0.0.1", first.Src);
        var stream = Assert.Single(rx.Streams);
        Assert.Equal(48000, stream.SampleRate);
    }
}

public class ShareDedupTests
{
    [Fact]
    public void PassesEachPacketOnceAndAcceptsARestart()
    {
        using var share = new LanShare("test");
        var sender = Guid.NewGuid();
        SharePacket P(uint seq) => new(sender, "w1", seq, null, null);
        Assert.True(share.IsNew(P(10)));
        Assert.False(share.IsNew(P(10)));   // same packet by broadcast
        Assert.True(share.IsNew(P(11)));
        Assert.False(share.IsNew(P(9)));    // late duplicate
        Assert.True(share.IsNew(P(5000)));  // jump ahead
        Assert.True(share.IsNew(P(1)));     // the other PC restarted
    }
}
