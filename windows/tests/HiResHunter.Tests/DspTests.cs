using HiResHunter.Core;
using Xunit;

public class DspTests
{
    private static float[] Sine(double freq, double amplitude, double rate, double seconds, double phase = 0)
    {
        var a = new float[(int)(rate * seconds)];
        for (int i = 0; i < a.Length; i++) a[i] = (float)(amplitude * Math.Sin(2 * Math.PI * freq * i / rate + phase));
        return a;
    }

    private static double Amp(double dbfs) => Math.Pow(10, dbfs / 20);

    [Theory]
    [InlineData(44100)]
    [InlineData(48000)]
    [InlineData(96000)]
    [InlineData(192000)]
    public void Ebu1kHzAtMinus23IsMinus23Lufs(double rate)
    {
        // EBU Tech 3341: 1 kHz sine at −23 dBFS in both channels reads −23.0 LUFS.
        var s = Sine(1000, Amp(-23), rate, 20);
        var m = new LoudnessMeter(rate);
        for (int i = 0; i < s.Length; i += 4800) m.Process(s.AsSpan(i, Math.Min(4800, s.Length - i)), s.AsSpan(i, Math.Min(4800, s.Length - i)));
        var v = m.FinalValues();
        Assert.InRange(v.Integrated, -23.1, -22.9);
        Assert.InRange(v.Momentary, -23.1, -22.9);
        Assert.InRange(v.ShortTerm, -23.1, -22.9);
        Assert.InRange(v.Range, 0, 0.1);
    }

    [Fact]
    public void StepGivesLoudnessRange()
    {
        // 10 s at −20 dBFS then 10 s at −6: LRA close to 14 (MusicScope read 14.0 for the same tone).
        const double rate = 48000;
        var s = Sine(1000, Amp(-20), rate, 10).Concat(Sine(1000, Amp(-6), rate, 10)).ToArray();
        var m = new LoudnessMeter(rate);
        m.Process(s, s);
        Assert.InRange(m.FinalValues().Range, 13.0, 14.5);
    }

    [Fact]
    public void TruePeakFindsInterSamplePeak()
    {
        // fs/4 sine with 45° phase: every sample sits at 0.707 of the real peak.
        const double rate = 48000;
        var s = Sine(rate / 4, 0.5, rate, 0.1, Math.PI / 4);
        var meter = new LevelMeter(rate);
        meter.Process(s, s);
        Assert.InRange(meter.Left.Peak, 0.35, 0.36);
        Assert.InRange(meter.Left.TruePeak, 0.48, 0.52);
    }

    [Fact]
    public void RmsOfSineIsAmplitudeOverRoot2()
    {
        const double rate = 48000;
        var s = Sine(1000, 0.5, rate, 1);
        var meter = new LevelMeter(rate);
        meter.Process(s, s);
        Assert.InRange(meter.Left.Rms, 0.35, 0.357);
        Assert.Equal(0, meter.Left.Clips);
    }

    [Fact]
    public void SpectrumPeakIsAtToneAndReadsItsLevel()
    {
        const double rate = 48000;
        var sa = new SpectrumAnalyzer(rate);
        Assert.Equal(8192, sa.Size);
        var s = Sine(1000, 1, rate, 0.5);
        sa.Push(s, s);
        var mags = new float[sa.BinCount];
        sa.Magnitudes(mags);
        int best = Array.IndexOf(mags, mags.Max());
        Assert.InRange(sa.Frequency(best), 990, 1010);
        Assert.InRange(mags.Max(), -1.6, 0.1); // Hann scalloping at most 1.42 dB
    }

    [Fact]
    public void SpectrumSizeFollowsRate()
    {
        Assert.Equal(16384, SpectrumAnalyzer.DefaultSize(96000));
        Assert.Equal(32768, SpectrumAnalyzer.DefaultSize(192000));
    }

    [Fact]
    public void FftMatchesDft()
    {
        var fft = new Fft(64);
        var rnd = new Random(1);
        var re = Enumerable.Range(0, 64).Select(_ => rnd.NextDouble() - 0.5).ToArray();
        var im = new double[64];
        var copy = (double[])re.Clone();
        fft.Forward(re, im);
        for (int k = 0; k < 64; k++)
        {
            double r = 0, i = 0;
            for (int n = 0; n < 64; n++) { r += copy[n] * Math.Cos(-2 * Math.PI * k * n / 64); i += copy[n] * Math.Sin(-2 * Math.PI * k * n / 64); }
            Assert.Equal(r, re[k], 9);
            Assert.Equal(i, im[k], 9);
        }
    }

    [Fact]
    public void StereoCorrelation()
    {
        const double rate = 48000;
        var s = Sine(500, 0.5, rate, 0.5);
        var inv = s.Select(x => -x).ToArray();
        var a = new StereoAnalyzer(rate);
        a.Process(s, s);
        Assert.InRange(a.Values.Correlation, 0.999, 1.001);
        a = new StereoAnalyzer(rate);
        a.Process(s, inv);
        Assert.InRange(a.Values.Correlation, -1.001, -0.999);
        Assert.InRange(a.Values.MidRms, 0, 1e-6);
    }

    [Fact]
    public void RadarPositionsAreMonotonic()
    {
        Assert.Equal(0.95, RadarHistory.Position(0), 6);
        Assert.Equal(0.16, RadarHistory.Position(-60), 6);
        double last = -1;
        for (float db = -100; db <= 3; db += 0.5f)
        {
            double p = RadarHistory.Position(db);
            Assert.True(p >= last);
            last = p;
        }
    }

    [Fact]
    public void RadarWrapsAndComputesPlr()
    {
        var h = new RadarHistory { Revolution = 60 };
        for (int i = 0; i < 601; i++) h.Push(-20, -21, -3);
        Assert.Equal(1, h.Head);
        Assert.Equal(17, h.Plr(0), 3);
    }

    [Fact]
    public void FifoDropsOldestOnOverflow()
    {
        var f = new StereoFifo(4);
        f.Write([1, 2, 3], [1, 2, 3]);
        f.Write([4, 5, 6], [4, 5, 6]);
        var l = new List<float>(); var r = new List<float>();
        f.Drain(l, r);
        Assert.Equal([3f, 4, 5, 6], l);
    }

    [Fact]
    public void NoteNames()
    {
        Assert.Equal("A4", NoteName.Of(440));
        Assert.Equal("C4", NoteName.Of(261.6256));
    }
}

public class CaptureTests
{
    [Fact]
    public void DecodesFloatStereo()
    {
        var f = new CaptureFormat(48000, 32, 2, SampleEncoding.Float);
        var bytes = new byte[16];
        BitConverter.GetBytes(0.5f).CopyTo(bytes, 0);
        BitConverter.GetBytes(-0.25f).CopyTo(bytes, 4);
        BitConverter.GetBytes(1f).CopyTo(bytes, 8);
        BitConverter.GetBytes(0f).CopyTo(bytes, 12);
        float[] l = new float[2], r = new float[2];
        Assert.Equal(2, SampleDecoder.Decode(bytes, f, l, r));
        Assert.Equal([0.5f, 1f], l);
        Assert.Equal([-0.25f, 0f], r);
    }

    [Fact]
    public void Decodes24BitWithSignAndUsesFirstTwoOfSixChannels()
    {
        var f = new CaptureFormat(96000, 24, 6, SampleEncoding.Pcm);
        var bytes = new byte[18];
        bytes[0] = 0x00; bytes[1] = 0x00; bytes[2] = 0xC0;  // −0.5
        bytes[3] = 0x00; bytes[4] = 0x00; bytes[5] = 0x40;  // +0.5
        bytes[6] = 0xFF; bytes[7] = 0xFF; bytes[8] = 0x7F;  // centre channel, ignored
        float[] l = new float[1], r = new float[1];
        SampleDecoder.Decode(bytes, f, l, r);
        Assert.Equal(-0.5f, l[0]);
        Assert.Equal(0.5f, r[0]);
        Assert.Contains("L/R", f.Describe());
    }

    [Fact]
    public void MonoIsCopiedToBoth()
    {
        var f = new CaptureFormat(44100, 16, 1, SampleEncoding.Pcm);
        var bytes = BitConverter.GetBytes((short)-16384);
        float[] l = new float[1], r = new float[1];
        SampleDecoder.Decode(bytes, f, l, r);
        Assert.Equal(-0.5f, l[0]);
        Assert.Equal(-0.5f, r[0]);
    }

    [Fact]
    public void LayoutsFitTheGridWithoutOverlap()
    {
        foreach (var layout in DashboardLayout.Presets)
        {
            var used = new bool[DashboardLayout.Columns, DashboardLayout.Rows];
            foreach (var b in layout.Blocks)
                for (int c = b.Column; c < b.Column + b.ColumnSpan; c++)
                    for (int r = b.Row; r < b.Row + b.RowSpan; r++)
                    {
                        Assert.False(used[c, r], $"{layout.Name}: overlap at {c},{r}");
                        used[c, r] = true;
                    }
        }
        Assert.Contains(DashboardLayout.Standard.Blocks, b => b.Kind == BlockKind.Radar);
    }
}

public class MixerTests
{
    private static float[] Sine(double f, double amp, double rate, int n) =>
        Enumerable.Range(0, n).Select(i => (float)(amp * Math.Sin(2 * Math.PI * f * i / rate))).ToArray();

    private static double Rms(float[] a, int from) => Math.Sqrt(a.Skip(from).Select(x => (double)x * x).Average());

    [Fact]
    public void GainAndMute()
    {
        var s = new StripSettings { GainDb = -6 };
        var p = new StripProcessor(48000, s);
        var l = Sine(1000, 1, 48000, 4800); var r = (float[])l.Clone();
        p.Process(l, r);
        Assert.InRange(p.Peak, 0.49, 0.51);
        s.Mute = true;
        p.Process(l, r);
        Assert.Equal(0, p.Peak);
    }

    [Theory]
    [InlineData(30, 1)]    // low shelf, well below 100 Hz
    [InlineData(1000, 2)]  // mid
    [InlineData(16000, 3)] // high shelf, well above 8 kHz
    public void EqBoostsItsBand(double freq, int band)
    {
        var s = new StripSettings();
        if (band == 1) s.LowDb = 6; else if (band == 2) s.MidDb = 6; else s.HighDb = 6;
        var p = new StripProcessor(48000, s);
        var l = Sine(freq, 0.1, 48000, 48000); var r = (float[])l.Clone();
        double before = Rms(l, 24000);
        p.Process(l, r);
        double gainDb = 20 * Math.Log10(Rms(l, 24000) / before);
        Assert.InRange(gainDb, band == 2 ? 5.5 : 4.5, 6.5);
    }

    [Fact]
    public void EqLeavesOtherBandsMostlyAlone()
    {
        var s = new StripSettings { HighDb = 12 };
        var p = new StripProcessor(48000, s);
        var l = Sine(100, 0.1, 48000, 48000); var r = (float[])l.Clone();
        double before = Rms(l, 24000);
        p.Process(l, r);
        Assert.InRange(20 * Math.Log10(Rms(l, 24000) / before), -0.5, 0.5);
    }

    [Fact]
    public void CompressorReducesLoudPartsByRatio()
    {
        var s = new StripSettings { Compressor = true, ThresholdDb = -20, Ratio = 4 };
        var p = new StripProcessor(48000, s);
        var l = Sine(1000, 1, 48000, 48000); var r = (float[])l.Clone(); // 0 dBFS = 20 dB over
        p.Process(l, r);
        // 20 dB over at 4:1 → 15 dB down (the detector follows the peaks, so allow some slack)
        Assert.InRange(20 * Math.Log10(l.Skip(40000).Max(Math.Abs)), -16.5, -13.5);
        Assert.InRange(p.GainReductionDb, -16.5, -13.5);
    }

    [Fact]
    public void DriftBufferPassesAudioAndAbsorbsClockDifference()
    {
        var buf = new DriftBuffer(2400);
        var outL = new float[480]; var outR = new float[480];
        var input = Sine(440, 0.5, 48000, 480 * 1000);
        int written = 0;
        // 入力が 0.2 % 速い時計で届く
        for (int block = 0; block < 900; block++)
        {
            int n = block % 5 == 0 ? 481 : 480;
            buf.Write(input.AsSpan(written, n), input.AsSpan(written, n));
            written += n;
            buf.Read(outL, outR);
        }
        Assert.InRange(buf.Fill, 1200, 4800);
        Assert.True(buf.Ratio > 1);
        Assert.InRange(outL.Max(), 0.45, 0.51);
    }

    [Fact]
    public void DriftBufferOutputsSilenceUntilFilled()
    {
        var buf = new DriftBuffer(2400);
        buf.Write(new float[100], new float[100]);
        var l = new float[64]; Array.Fill(l, 1f); var r = new float[64];
        buf.Read(l, r);
        Assert.All(l, x => Assert.Equal(0, x));
    }
}

public class VbanTests
{
    [Theory]
    [InlineData(Vban.Format.Int16, 1.0 / 32768)]
    [InlineData(Vban.Format.Int24, 1.0 / 8388608)]
    [InlineData(Vban.Format.Float32, 1e-7)]
    public void RoundTrip(Vban.Format fmt, double tolerance)
    {
        var p = new VbanPacketizer("Music", 96000, fmt);
        var packets = new List<byte[]>();
        int n = 1000;
        var l = Enumerable.Range(0, n).Select(i => (float)(0.9 * Math.Sin(i * 0.01))).ToArray();
        var r = l.Select(x => -x / 2).ToArray();
        p.Write(l, r, m => packets.Add(m.ToArray()));
        int per = Vban.SamplesPerPacket(2, fmt);
        Assert.Equal(n / per, packets.Count);
        var outL = new List<float>(); var outR = new List<float>();
        for (int k = 0; k < packets.Count; k++)
        {
            Assert.True(Vban.TryParse(packets[k], out var h));
            Assert.Equal(96000, h.SampleRate);
            Assert.Equal(2, h.Channels);
            Assert.Equal(per, h.Samples);
            Assert.Equal("Music", h.StreamName);
            Assert.Equal((uint)k, h.Counter);
            var a = new float[h.Samples]; var b = new float[h.Samples];
            Vban.Decode(packets[k], h, a, b);
            outL.AddRange(a); outR.AddRange(b);
        }
        for (int i = 0; i < outL.Count; i++)
        {
            Assert.InRange(outL[i] - l[i], -tolerance, tolerance);
            Assert.InRange(outR[i] - r[i], -tolerance, tolerance);
        }
    }

    [Fact]
    public void HeaderMatchesTheSpec()
    {
        var p = new VbanPacketizer("Stream1", 48000, Vban.Format.Int16);
        byte[]? first = null;
        p.Write(new float[256], new float[256], m => first ??= m.ToArray());
        Assert.NotNull(first);
        Assert.Equal("VBAN"u8.ToArray(), first![..4]);
        Assert.Equal(3, first[4]);    // 48 kHz, audio
        Assert.Equal(255, first[5]);  // 256 samples
        Assert.Equal(1, first[6]);    // stereo
        Assert.Equal(1, first[7]);    // 16-bit PCM
        Assert.Equal(28 + 256 * 4, first.Length);
    }

    [Fact]
    public void ReadsMonoAndRejectsOtherPackets()
    {
        var pkt = new byte[28 + 4 * 2];
        "VBAN"u8.CopyTo(pkt); pkt[4] = 16; pkt[5] = 3; pkt[6] = 0; pkt[7] = 1; // 44.1k, 4 samples, mono, int16
        BitConverter.GetBytes((short)16384).CopyTo(pkt, 28);
        Assert.True(Vban.TryParse(pkt, out var h));
        Assert.Equal(44100, h.SampleRate);
        var l = new float[4]; var r = new float[4];
        Vban.Decode(pkt, h, l, r);
        Assert.Equal(0.5f, l[0]); Assert.Equal(0.5f, r[0]);
        pkt[4] = 0x40; // text sub-protocol
        Assert.False(Vban.TryParse(pkt, out _));
        Assert.False(Vban.TryParse(pkt.AsSpan(0, 20), out _));
    }

    [Fact]
    public void DriftBufferConvertsRates()
    {
        var b = new DriftBuffer(2205) { RateRatio = 44100.0 / 48000 };
        var chunk = new float[441];
        for (int i = 0; i < 30; i++) b.Write(chunk, chunk);   // 0.3 s at 44.1k (under capacity)
        var l = new float[480]; var r = new float[480];
        int reads = 0;
        while (b.Fill > 2205 + 100 && reads < 1000) { b.Read(l, r); reads++; }
        // (13230 - 2205) input frames at about 441 per 10 ms read → ~25 reads (a little fewer: it speeds up while over target)
        Assert.InRange(reads, 22, 26);
    }
}
