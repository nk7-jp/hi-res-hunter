using System.Buffers.Binary;
using System.Text;

namespace HiResHunter.Core;

/// <summary>同じ LAN のほかの PC に送る、解析結果の数値（100 ms ごと）。</summary>
public sealed record ShareNumbers(double SampleRate, string Format, ChannelLevels Left, ChannelLevels Right,
    LoudnessValues Loudness, StereoValues Stereo, float SlotPeakDb);

/// <summary>同じ LAN のほかの PC に送る、グラフ用の値（約 15 fps）。スペクトラムは 0.5 dB 刻みに丸める。</summary>
public sealed record ShareGraph(double SampleRate, float[] Spectrum, (float X, float Y)[] Points, float ScopeGain)
{
    /// <summary>受け取った側が使う FFT の点数（ビン数の 2 倍）。</summary>
    public int FftSize => Spectrum.Length * 2;
}

public sealed record SharePacket(Guid Sender, string Name, uint Sequence, ShareNumbers? Numbers, ShareGraph? Graph);

/// <summary>
/// LAN で解析結果を送るときの形。UDP のマルチキャストに 1 つずつ載せるので、1 つ 20 KB 以下に収める。
/// 音そのものは送らない。
/// </summary>
public static class ShareProtocol
{
    public const string Group = "239.255.77.77";
    public const int Port = 47877;
    public const int MaxBins = 8192;
    public const int MaxPoints = 256;
    private static readonly byte[] Magic = "HRH"u8.ToArray();
    private const byte Version = 1, NumbersType = 1, GraphType = 2;

    public static byte[] Encode(Guid sender, string name, uint seq, ShareNumbers n)
    {
        var w = new Writer();
        Header(w, sender, name, seq, NumbersType);
        w.F64(n.SampleRate);
        w.Str(n.Format);
        Channel(w, n.Left);
        Channel(w, n.Right);
        var l = n.Loudness;
        foreach (var v in new[] { l.Momentary, l.ShortTerm, l.Integrated, l.Range, l.MaxMomentary, l.MaxShortTerm }) w.F32((float)v);
        var s = n.Stereo;
        foreach (var v in new[] { s.Correlation, s.LeftRms, s.RightRms, s.MidRms, s.SideRms }) w.F32(v);
        w.F32(n.SlotPeakDb);
        return w.ToArray();
    }

    /// <summary>スペクトラムは MaxBins を超えると隣どうしの最大値でまとめる。</summary>
    public static byte[] Encode(Guid sender, string name, uint seq, double sampleRate, ReadOnlySpan<float> spectrum,
        ReadOnlySpan<(float X, float Y)> points, float scopeGain)
    {
        var w = new Writer();
        Header(w, sender, name, seq, GraphType);
        w.F64(sampleRate);
        int factor = Math.Max(1, (spectrum.Length + MaxBins - 1) / MaxBins);
        int bins = spectrum.Length / factor;
        w.U16((ushort)bins);
        for (int i = 0; i < bins; i++)
        {
            float m = float.NegativeInfinity;
            for (int k = 0; k < factor; k++) m = Math.Max(m, spectrum[i * factor + k]);
            w.U8(DbToByte(m));
        }
        w.F32(scopeGain);
        int step = Math.Max(1, (points.Length + MaxPoints - 1) / MaxPoints);
        int count = points.Length / step;
        w.U16((ushort)count);
        for (int i = 0; i < count; i++)
        {
            var p = points[i * step];
            w.I8((sbyte)Math.Clamp(Math.Round(p.X * 127), -127, 127));
            w.I8((sbyte)Math.Clamp(Math.Round(p.Y * 127), -127, 127));
        }
        return w.ToArray();
    }

    /// <returns>読めなければ null（ほかのアプリの通信や、新しすぎる版のものなど）</returns>
    public static SharePacket? Decode(ReadOnlySpan<byte> data)
    {
        try
        {
            var r = new Reader(data.ToArray());
            if (!r.Bytes(3).SequenceEqual(Magic) || r.U8() != Version) return null;
            byte type = r.U8();
            var sender = new Guid(r.Bytes(16));
            uint seq = r.U32();
            string name = r.Str();
            if (type == NumbersType)
            {
                double rate = r.F64();
                string format = r.Str();
                var left = ReadChannel(r);
                var right = ReadChannel(r);
                var loud = new LoudnessValues(r.F32(), r.F32(), r.F32(), r.F32(), r.F32(), r.F32());
                var stereo = new StereoValues(r.F32(), r.F32(), r.F32(), r.F32(), r.F32());
                float slot = r.F32();
                return new SharePacket(sender, name, seq, new ShareNumbers(rate, format, left, right, loud, stereo, slot), null);
            }
            if (type == GraphType)
            {
                double rate = r.F64();
                int bins = r.U16();
                var spectrum = new float[bins];
                for (int i = 0; i < bins; i++) spectrum[i] = ByteToDb(r.U8());
                float gain = r.F32();
                int count = r.U16();
                var points = new (float, float)[count];
                for (int i = 0; i < count; i++) points[i] = (r.I8() / 127f, r.I8() / 127f);
                return new SharePacket(sender, name, seq, null, new ShareGraph(rate, spectrum, points, gain));
            }
            return null;
        }
        catch (Exception e) when (e is IndexOutOfRangeException or ArgumentException) { return null; }
    }

    /// <summary>-127.5〜0 dB を 0.5 dB 刻みで 0〜255 に。それより小さい値（無音）は 0。</summary>
    public static byte DbToByte(float db) => float.IsFinite(db) ? (byte)Math.Clamp(Math.Round((db + 127.5) * 2), 0, 255) : (byte)0;

    public static float ByteToDb(byte b) => b == 0 ? -200f : b / 2f - 127.5f;

    private static void Header(Writer w, Guid sender, string name, uint seq, byte type)
    {
        w.Raw(Magic);
        w.U8(Version);
        w.U8(type);
        w.Raw(sender.ToByteArray());
        w.U32(seq);
        w.Str(name);
    }

    private static void Channel(Writer w, ChannelLevels c)
    {
        w.F32(c.Peak); w.F32(c.Rms); w.F32(c.TruePeak); w.F32(c.MaxPeak); w.F32(c.MaxTruePeak); w.I32(c.Clips);
    }

    private static ChannelLevels ReadChannel(Reader r) => new(r.F32(), r.F32(), r.F32(), r.F32(), r.F32(), r.I32());

    private sealed class Writer
    {
        private readonly MemoryStream _s = new();
        public void Raw(ReadOnlySpan<byte> b) => _s.Write(b);
        public void U8(byte v) => _s.WriteByte(v);
        public void I8(sbyte v) => _s.WriteByte((byte)v);
        public void U16(ushort v) { Span<byte> b = stackalloc byte[2]; BinaryPrimitives.WriteUInt16LittleEndian(b, v); _s.Write(b); }
        public void U32(uint v) { Span<byte> b = stackalloc byte[4]; BinaryPrimitives.WriteUInt32LittleEndian(b, v); _s.Write(b); }
        public void I32(int v) { Span<byte> b = stackalloc byte[4]; BinaryPrimitives.WriteInt32LittleEndian(b, v); _s.Write(b); }
        public void F32(float v) { Span<byte> b = stackalloc byte[4]; BinaryPrimitives.WriteSingleLittleEndian(b, v); _s.Write(b); }
        public void F64(double v) { Span<byte> b = stackalloc byte[8]; BinaryPrimitives.WriteDoubleLittleEndian(b, v); _s.Write(b); }
        public void Str(string s)
        {
            var b = Encoding.UTF8.GetBytes(s);
            if (b.Length > 255) b = b[..255];
            U8((byte)b.Length);
            Raw(b);
        }
        public byte[] ToArray() => _s.ToArray();
    }

    private sealed class Reader(byte[] data)
    {
        private int _p;
        public ReadOnlySpan<byte> Bytes(int n) { if (_p + n > data.Length) throw new IndexOutOfRangeException(); var s = data.AsSpan(_p, n); _p += n; return s; }
        public byte U8() => Bytes(1)[0];
        public sbyte I8() => (sbyte)Bytes(1)[0];
        public ushort U16() => BinaryPrimitives.ReadUInt16LittleEndian(Bytes(2));
        public uint U32() => BinaryPrimitives.ReadUInt32LittleEndian(Bytes(4));
        public int I32() => BinaryPrimitives.ReadInt32LittleEndian(Bytes(4));
        public float F32() => BinaryPrimitives.ReadSingleLittleEndian(Bytes(4));
        public double F64() => BinaryPrimitives.ReadDoubleLittleEndian(Bytes(8));
        public string Str() { int n = U8(); return Encoding.UTF8.GetString(Bytes(n)); }
    }
}
