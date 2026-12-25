namespace HiResHunter.Core;

public enum SampleEncoding { Float, Pcm }

/// <summary>Describes interleaved capture data. Only the first two channels are analysed; mono is copied to both.</summary>
public sealed record CaptureFormat(int SampleRate, int BitsPerSample, int Channels, SampleEncoding Encoding, int ValidBits = 0)
{
    public int BlockAlign => BitsPerSample / 8 * Channels;

    public string Describe()
    {
        string bits = Encoding == SampleEncoding.Float ? $"{BitsPerSample} bit float"
            : ValidBits > 0 && ValidBits != BitsPerSample ? $"{ValidBits} bit" : $"{BitsPerSample} bit";
        string ch = Channels switch { 1 => "モノラル", 2 => "ステレオ", _ => $"{Channels} ch（L/R だけ解析）" };
        return $"{SampleRate / 1000.0:0.0##} kHz · {bits} · {ch}";
    }

    public bool IsSupported => Encoding == SampleEncoding.Float ? BitsPerSample is 32 or 64 : BitsPerSample is 16 or 24 or 32;
}

/// <summary>Turns interleaved bytes into left/right float samples.</summary>
public static class SampleDecoder
{
    public static int Decode(ReadOnlySpan<byte> data, CaptureFormat f, Span<float> left, Span<float> right)
    {
        int frames = Math.Min(data.Length / f.BlockAlign, Math.Min(left.Length, right.Length));
        int bytes = f.BitsPerSample / 8;
        for (int i = 0; i < frames; i++)
        {
            int o = i * f.BlockAlign;
            float l = Read(data.Slice(o, bytes), f);
            left[i] = l;
            right[i] = f.Channels > 1 ? Read(data.Slice(o + bytes, bytes), f) : l;
        }
        return frames;
    }

    private static float Read(ReadOnlySpan<byte> b, CaptureFormat f)
    {
        if (f.Encoding == SampleEncoding.Float)
            return f.BitsPerSample == 32 ? BitConverter.ToSingle(b) : (float)BitConverter.ToDouble(b);
        return f.BitsPerSample switch
        {
            16 => BitConverter.ToInt16(b) / 32768f,
            24 => ((b[0] | (b[1] << 8) | (b[2] << 16)) << 8 >> 8) / 8388608f,
            _ => BitConverter.ToInt32(b) / 2147483648f,
        };
    }
}
