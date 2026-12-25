using System.Buffers.Binary;
using System.Text;

namespace HiResHunter.Core;

/// <summary>
/// VBAN（VB-Audio の LAN 音声の決まり）の音声パケット。VoiceMeeter や VBAN Receptor と互換。
/// 28 バイトの見出し（"VBAN"・周波数・1 パケットのサンプル数・チャンネル数・形式・ストリーム名 16 バイト・通し番号）のあとに、
/// 圧縮しない PCM が続く。UDP 6980 番、1 パケット最大 256 サンプル・本体 1436 バイト。
/// </summary>
public static class Vban
{
    public const int Port = 6980;
    public const int HeaderSize = 28;
    public const int MaxData = 1436;
    public const int MaxSamples = 256;

    private static readonly int[] Rates =
    [
        6000, 12000, 24000, 48000, 96000, 192000, 384000,
        8000, 16000, 32000, 64000, 128000, 256000, 512000,
        11025, 22050, 44100, 88200, 176400, 352800, 705600,
    ];

    public static int RateIndex(int rate) => Array.IndexOf(Rates, rate);
    public static int RateOf(int index) => index >= 0 && index < Rates.Length ? Rates[index] : 0;

    public enum Format : byte { Int16 = 1, Int24 = 2, Int32 = 3, Float32 = 4 }

    public static int BytesPerSample(Format f) => f switch { Format.Int16 => 2, Format.Int24 => 3, _ => 4 };

    public readonly record struct Header(int SampleRate, int Samples, int Channels, Format Format, string StreamName, uint Counter);

    /// <summary>音声パケットなら見出しを読む。音声でない・形式が分からないものは false。</summary>
    public static bool TryParse(ReadOnlySpan<byte> packet, out Header header)
    {
        header = default;
        if (packet.Length < HeaderSize || packet[0] != 'V' || packet[1] != 'B' || packet[2] != 'A' || packet[3] != 'N') return false;
        if ((packet[4] & 0xE0) != 0) return false; // 音声以外（シリアル・テキスト）
        if ((packet[7] & 0xF0) != 0) return false; // PCM 以外（圧縮）
        int rate = RateOf(packet[4] & 0x1F);
        var fmt = (Format)(packet[7] & 0x07);
        if (rate == 0 || fmt is not (Format.Int16 or Format.Int24 or Format.Int32 or Format.Float32)) return false;
        int samples = packet[5] + 1, channels = packet[6] + 1;
        if (packet.Length < HeaderSize + samples * channels * BytesPerSample(fmt)) return false;
        var name = packet.Slice(8, 16);
        int end = name.IndexOf((byte)0);
        header = new Header(rate, samples, channels, fmt, Encoding.UTF8.GetString(end < 0 ? name : name[..end]),
            BinaryPrimitives.ReadUInt32LittleEndian(packet.Slice(24, 4)));
        return true;
    }

    /// <summary>本体を左右の float にする。モノラルは両方へ、3 チャンネル以上は最初の 2 つ。</summary>
    public static void Decode(ReadOnlySpan<byte> packet, in Header h, Span<float> left, Span<float> right)
    {
        int bps = BytesPerSample(h.Format), stride = bps * h.Channels;
        var data = packet[HeaderSize..];
        for (int i = 0; i < h.Samples; i++)
        {
            var frame = data.Slice(i * stride, stride);
            left[i] = Sample(frame, h.Format);
            right[i] = h.Channels > 1 ? Sample(frame[bps..], h.Format) : left[i];
        }
    }

    private static float Sample(ReadOnlySpan<byte> b, Format f) => f switch
    {
        Format.Int16 => BinaryPrimitives.ReadInt16LittleEndian(b) / 32768f,
        Format.Int24 => ((b[0] | b[1] << 8 | b[2] << 16) << 8 >> 8) / 8388608f,
        Format.Int32 => BinaryPrimitives.ReadInt32LittleEndian(b) / 2147483648f,
        _ => BinaryPrimitives.ReadSingleLittleEndian(b),
    };

    /// <summary>1 パケットに入れるサンプル数（256 と本体 1436 バイトの小さいほう）。</summary>
    public static int SamplesPerPacket(int channels, Format f) => Math.Min(MaxSamples, MaxData / (channels * BytesPerSample(f)));
}

/// <summary>左右の float を VBAN パケットに詰める。届いた順に Send に渡す。</summary>
public sealed class VbanPacketizer
{
    private readonly byte[] _packet;
    private readonly int _perPacket, _bps;
    private int _filled;
    private uint _counter;

    public VbanPacketizer(string streamName, int sampleRate, Vban.Format format = Vban.Format.Int24)
    {
        int ri = Vban.RateIndex(sampleRate);
        if (ri < 0) throw new ArgumentException($"VBAN で送れない周波数です: {sampleRate} Hz");
        Format = format;
        SampleRate = sampleRate;
        _bps = Vban.BytesPerSample(format);
        _perPacket = Vban.SamplesPerPacket(2, format);
        _packet = new byte[Vban.HeaderSize + _perPacket * 2 * _bps];
        "VBAN"u8.CopyTo(_packet);
        _packet[4] = (byte)ri;           // 音声・周波数
        _packet[5] = (byte)(_perPacket - 1);
        _packet[6] = 1;                  // 2 チャンネル
        _packet[7] = (byte)format;       // PCM
        var name = Encoding.UTF8.GetBytes(streamName);
        name.AsSpan(0, Math.Min(name.Length, 16)).CopyTo(_packet.AsSpan(8, 16));
    }

    public Vban.Format Format { get; }
    public int SampleRate { get; }

    public void Write(ReadOnlySpan<float> left, ReadOnlySpan<float> right, Action<ReadOnlyMemory<byte>> send)
    {
        for (int i = 0; i < left.Length; i++)
        {
            var at = _packet.AsSpan(Vban.HeaderSize + _filled * 2 * _bps);
            Put(at, left[i]);
            Put(at[_bps..], right[i]);
            if (++_filled < _perPacket) continue;
            BinaryPrimitives.WriteUInt32LittleEndian(_packet.AsSpan(24, 4), _counter++);
            send(_packet);
            _filled = 0;
        }
    }

    private void Put(Span<byte> b, float v)
    {
        v = Math.Clamp(v, -1f, 1f);
        switch (Format)
        {
            case Vban.Format.Int16: BinaryPrimitives.WriteInt16LittleEndian(b, (short)Math.Clamp(MathF.Round(v * 32768f), -32768, 32767)); break;
            case Vban.Format.Int24:
                int x = (int)Math.Clamp(MathF.Round(v * 8388608f), -8388608, 8388607);
                b[0] = (byte)x; b[1] = (byte)(x >> 8); b[2] = (byte)(x >> 16); break;
            case Vban.Format.Int32: BinaryPrimitives.WriteInt32LittleEndian(b, (int)Math.Clamp(Math.Round(v * 2147483648.0), int.MinValue, int.MaxValue)); break;
            default: BinaryPrimitives.WriteSingleLittleEndian(b, v); break;
        }
    }
}
