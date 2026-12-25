namespace HiResHunter.Core;

/// <summary>Hands stereo samples from the capture thread to the analysis thread. Overflow drops the oldest.</summary>
public sealed class StereoFifo(int capacity = 1 << 18)
{
    private readonly float[] _l = new float[capacity], _r = new float[capacity];
    private int _write, _count;
    private readonly Lock _lock = new();

    public void Write(ReadOnlySpan<float> l, ReadOnlySpan<float> r)
    {
        int n = Math.Min(Math.Min(l.Length, r.Length), capacity);
        lock (_lock)
        {
            for (int i = 0; i < n; i++)
            {
                _l[_write] = l[i]; _r[_write] = r[i];
                if (++_write == capacity) _write = 0;
            }
            _count = Math.Min(_count + n, capacity);
        }
    }

    /// <summary>Moves every pending sample into the lists (replacing their contents).</summary>
    public void Drain(List<float> l, List<float> r)
    {
        lock (_lock)
        {
            l.Clear(); r.Clear();
            int read = _write - _count;
            if (read < 0) read += capacity;
            for (int i = 0; i < _count; i++)
            {
                l.Add(_l[read]); r.Add(_r[read]);
                if (++read == capacity) read = 0;
            }
            _count = 0;
        }
    }

    public void Reset() { lock (_lock) { _count = 0; _write = 0; } }
}
