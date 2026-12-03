namespace VoipRecorder.Core.Audio;

/// <summary>
/// Wait-free / lock-free Single-Producer Single-Consumer (SPSC) float ring buffer.
/// </summary>
public sealed class LockFreeRingBuffer
{
    private readonly float[] _buffer;
    private readonly int _slotCount;
    private int _writeIndex;
    private int _readIndex;

    public int Capacity { get; }

    public LockFreeRingBuffer(int capacity)
    {
        if (capacity <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(capacity), "Capacity must be positive.");
        }

        Capacity = capacity;
        _slotCount = capacity + 1;
        _buffer = new float[_slotCount];
    }

    public int AvailableToRead
    {
        get
        {
            var w = Volatile.Read(ref _writeIndex);
            var r = Volatile.Read(ref _readIndex);
            return w >= r ? w - r : _slotCount - r + w;
        }
    }

    public int AvailableToWrite
    {
        get
        {
            var w = Volatile.Read(ref _writeIndex);
            var r = Volatile.Read(ref _readIndex);
            var used = w >= r ? w - r : _slotCount - r + w;
            return Capacity - used;
        }
    }

    public int Write(ReadOnlySpan<float> source)
    {
        if (source.IsEmpty)
        {
            return 0;
        }

        var w = Volatile.Read(ref _writeIndex);
        var r = Volatile.Read(ref _readIndex);
        var used = w >= r ? w - r : _slotCount - r + w;
        var avail = Capacity - used;
        var toWrite = Math.Min(source.Length, avail);
        if (toWrite <= 0)
        {
            return 0;
        }

        var firstChunk = Math.Min(toWrite, _slotCount - w);
        source[..firstChunk].CopyTo(_buffer.AsSpan(w, firstChunk));

        var remaining = toWrite - firstChunk;
        if (remaining > 0)
        {
            source.Slice(firstChunk, remaining).CopyTo(_buffer.AsSpan(0, remaining));
        }

        Volatile.Write(ref _writeIndex, (w + toWrite) % _slotCount);
        return toWrite;
    }

    public int Read(Span<float> destination)
    {
        if (destination.IsEmpty)
        {
            return 0;
        }

        var w = Volatile.Read(ref _writeIndex);
        var r = Volatile.Read(ref _readIndex);
        var avail = w >= r ? w - r : _slotCount - r + w;
        var toRead = Math.Min(destination.Length, avail);
        if (toRead <= 0)
        {
            return 0;
        }

        var firstChunk = Math.Min(toRead, _slotCount - r);
        _buffer.AsSpan(r, firstChunk).CopyTo(destination[..firstChunk]);

        var remaining = toRead - firstChunk;
        if (remaining > 0)
        {
            _buffer.AsSpan(0, remaining).CopyTo(destination.Slice(firstChunk, remaining));
        }

        Volatile.Write(ref _readIndex, (r + toRead) % _slotCount);
        return toRead;
    }

    public float[] Read(int count)
    {
        if (count <= 0)
        {
            return Array.Empty<float>();
        }

        var result = new float[count];
        var actual = Read(result.AsSpan());
        return actual == count ? result : result[..actual];
    }

    public int DropOldest(int count)
    {
        if (count <= 0)
        {
            return 0;
        }

        var w = Volatile.Read(ref _writeIndex);
        var r = Volatile.Read(ref _readIndex);
        var avail = w >= r ? w - r : _slotCount - r + w;
        var toDrop = Math.Min(count, avail);
        if (toDrop <= 0)
        {
            return 0;
        }

        Volatile.Write(ref _readIndex, (r + toDrop) % _slotCount);
        return toDrop;
    }

    public void Reset()
    {
        Volatile.Write(ref _writeIndex, 0);
        Volatile.Write(ref _readIndex, 0);
    }
}
