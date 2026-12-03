using System.Runtime.InteropServices;
using VoipRecorder.Core.Audio;

namespace VoipRecorder.Windows.Audio;

/// <summary>
/// Captures audio from a specific process tree (or all system audio excluding self)
/// using Windows 10 2004+ WASAPI Process Loopback (<c>VAD\Process_Loopback</c>).
/// Requires zero virtual audio drivers and no elevated privileges.
/// </summary>
public sealed class ProcessLoopbackCapture : IDisposable
{
    public const int TargetSampleRate = 48_000;
    private const int CaptureChannels = 2;

    private Thread? _captureThread;
    private ManualResetEventSlim? _stopSignal;
    private volatile bool _isDisposed;

    public void Start(int targetPid, bool includeProcessTree, LockFreeRingBuffer ringBuffer)
    {
        Stop();
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 19041))
        {
            throw new PlatformNotSupportedException("WASAPI Process Loopback 需要 Windows 10 2004 (Build 19041) 或以上版本。");
        }

        _stopSignal = new ManualResetEventSlim(false);
        Exception? startupError = null;
        using var startedSignal = new ManualResetEventSlim(false);

        _captureThread = new Thread(() =>
        {
            try
            {
                RunCaptureLoop(targetPid, includeProcessTree, ringBuffer, _stopSignal, startedSignal);
            }
            catch (Exception ex)
            {
                startupError = ex;
                startedSignal.Set();
            }
        })
        {
            IsBackground = true,
            Name = "WasapiProcessLoopbackThread",
            Priority = ThreadPriority.AboveNormal
        };

        // MTA is recommended for ActivateAudioInterfaceAsync
        _captureThread.SetApartmentState(ApartmentState.MTA);
        _captureThread.Start();

        startedSignal.Wait(TimeSpan.FromSeconds(5));
        if (startupError is not null)
        {
            Stop();
            throw startupError;
        }
    }

    public void Stop()
    {
        _stopSignal?.Set();
        if (_captureThread is { IsAlive: true })
        {
            _captureThread.Join(TimeSpan.FromSeconds(2));
        }
        _captureThread = null;
        _stopSignal?.Dispose();
        _stopSignal = null;
    }

    public void Dispose()
    {
        if (_isDisposed) return;
        _isDisposed = true;
        Stop();
    }

    private static unsafe void RunCaptureLoop(
        int targetPid,
        bool includeProcessTree,
        LockFreeRingBuffer ringBuffer,
        ManualResetEventSlim stopSignal,
        ManualResetEventSlim startedSignal)
    {
        var activationParams = new AUDIOCLIENT_ACTIVATION_PARAMS
        {
            ActivationType = 1, // AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK
            TargetProcessId = (uint)Math.Max(0, targetPid),
            ProcessLoopbackMode = includeProcessTree ? 0 : 1 // 0 = INCLUDE_TARGET_PROCESS_TREE, 1 = EXCLUDE_TARGET_PROCESS_TREE
        };

        var paramsSize = Marshal.SizeOf<AUDIOCLIENT_ACTIVATION_PARAMS>();
        var paramsPtr = Marshal.AllocHGlobal(paramsSize);
        var propVariantPtr = Marshal.AllocHGlobal(Marshal.SizeOf<PROPVARIANT_BLOB>());

        IAudioClient? audioClient = null;
        IAudioCaptureClient? captureClient = null;
        IntPtr eventHandle = IntPtr.Zero;

        try
        {
            Marshal.StructureToPtr(activationParams, paramsPtr, false);
            var prop = new PROPVARIANT_BLOB
            {
                vt = 65, // VT_BLOB
                cbSize = (uint)paramsSize,
                pBlobData = paramsPtr
            };
            Marshal.StructureToPtr(prop, propVariantPtr, false);

            var handler = new ActivateAudioInterfaceCompletionHandler();
            var iidAudioClient = typeof(IAudioClient).GUID;
            var hr = ActivateAudioInterfaceAsync(
                "VAD\\Process_Loopback",
                ref iidAudioClient,
                propVariantPtr,
                handler,
                out _);

            Marshal.ThrowExceptionForHR(hr);
            audioClient = handler.WaitForAudioClient(TimeSpan.FromSeconds(5));

            var waveFormat = new WAVEFORMATEX
            {
                wFormatTag = 3, // WAVE_FORMAT_IEEE_FLOAT
                nChannels = CaptureChannels,
                nSamplesPerSec = TargetSampleRate,
                wBitsPerSample = 32,
                nBlockAlign = CaptureChannels * 4,
                nAvgBytesPerSec = TargetSampleRate * CaptureChannels * 4,
                cbSize = 0
            };

            var formatPtr = Marshal.AllocHGlobal(Marshal.SizeOf<WAVEFORMATEX>());
            try
            {
                Marshal.StructureToPtr(waveFormat, formatPtr, false);
                const int AUDCLNT_SHAREMODE_SHARED = 0;
                const uint AUDCLNT_STREAMFLAGS_LOOPBACK = 0x00020000;
                const uint AUDCLNT_STREAMFLAGS_EVENTCALLBACK = 0x00040000;
                const long hnsBufferDuration = 200_000; // 20 ms

                hr = audioClient.Initialize(
                    AUDCLNT_SHAREMODE_SHARED,
                    AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
                    hnsBufferDuration,
                    0,
                    formatPtr,
                    IntPtr.Zero);
                Marshal.ThrowExceptionForHR(hr);
            }
            finally
            {
                Marshal.FreeHGlobal(formatPtr);
            }

            eventHandle = CreateEvent(IntPtr.Zero, false, false, null);
            if (eventHandle == IntPtr.Zero)
            {
                throw new InvalidOperationException("Failed to create WASAPI event handle.");
            }
            Marshal.ThrowExceptionForHR(audioClient.SetEventHandle(eventHandle));

            var iidCaptureClient = typeof(IAudioCaptureClient).GUID;
            Marshal.ThrowExceptionForHR(audioClient.GetService(ref iidCaptureClient, out var captureObj));
            captureClient = (IAudioCaptureClient)captureObj;

            var resampler = new LinearPcmResampler(TargetSampleRate, TargetSampleRate, CaptureChannels);
            Marshal.ThrowExceptionForHR(audioClient.Start());
            startedSignal.Set();

            using var waitHandle = new AutoResetEvent(false)
            {
                SafeWaitHandle = new Microsoft.Win32.SafeHandles.SafeWaitHandle(eventHandle, ownsHandle: false)
            };

            while (!stopSignal.IsSet)
            {
                waitHandle.WaitOne(20);
                DrainPackets(captureClient, resampler, ringBuffer);
            }

            audioClient.Stop();
        }
        finally
        {
            if (captureClient is not null) Marshal.ReleaseComObject(captureClient);
            if (audioClient is not null) Marshal.ReleaseComObject(audioClient);
            if (eventHandle != IntPtr.Zero) CloseHandle(eventHandle);
            Marshal.FreeHGlobal(propVariantPtr);
            Marshal.FreeHGlobal(paramsPtr);
        }
    }

    private static unsafe void DrainPackets(
        IAudioCaptureClient captureClient,
        LinearPcmResampler resampler,
        LockFreeRingBuffer ringBuffer)
    {
        while (true)
        {
            var hr = captureClient.GetNextPacketSize(out var packetFrames);
            if (hr < 0 || packetFrames == 0)
            {
                break;
            }

            hr = captureClient.GetBuffer(
                out var dataPtr,
                out var numFrames,
                out var flags,
                out _,
                out _);
            if (hr < 0)
            {
                break;
            }

            try
            {
                const uint AUDCLNT_BUFFERFLAGS_SILENT = 0x2;
                var totalSamples = (int)numFrames * CaptureChannels;
                if (totalSamples > 0)
                {
                    if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || dataPtr == IntPtr.Zero)
                    {
                        var silence = new float[totalSamples];
                        resampler.ProcessInterleavedToRingBuffer(silence, ringBuffer);
                    }
                    else
                    {
                        var span = new ReadOnlySpan<float>((void*)dataPtr, totalSamples);
                        resampler.ProcessInterleavedToRingBuffer(span, ringBuffer);
                    }
                }
            }
            finally
            {
                captureClient.ReleaseBuffer(numFrames);
            }
        }
    }

    [DllImport("Mmdevapi.dll", ExactSpelling = true, PreserveSig = true)]
    private static extern int ActivateAudioInterfaceAsync(
        [MarshalAs(UnmanagedType.LPWStr)] string deviceInterfacePath,
        ref Guid riid,
        IntPtr activationParams,
        IActivateAudioInterfaceCompletionHandler completionHandler,
        out IActivateAudioInterfaceAsyncOperation activationOperation);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateEvent(IntPtr lpEventAttributes, bool bManualReset, bool bInitialState, string? lpName);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [StructLayout(LayoutKind.Sequential)]
    private struct AUDIOCLIENT_ACTIVATION_PARAMS
    {
        public uint ActivationType;
        public uint TargetProcessId;
        public int ProcessLoopbackMode;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROPVARIANT_BLOB
    {
        public ushort vt;
        public ushort wReserved1;
        public ushort wReserved2;
        public ushort wReserved3;
        public uint cbSize;
        public IntPtr pBlobData;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEFORMATEX
    {
        public ushort wFormatTag;
        public ushort nChannels;
        public uint nSamplesPerSec;
        public uint nAvgBytesPerSec;
        public ushort nBlockAlign;
        public ushort wBitsPerSample;
        public ushort cbSize;
    }

    [ComImport]
    [Guid("94EA2B94-E9CC-49E0-C0FF-EE64CA8F5B90")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAgileObject { }

    [ComImport]
    [Guid("41D949AB-9862-444A-80F6-C261334DA5EB")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IActivateAudioInterfaceCompletionHandler
    {
        void ActivateCompleted(IActivateAudioInterfaceAsyncOperation activateOperation);
    }

    [ComImport]
    [Guid("72A22D78-CDE4-431D-B8CC-843A71199B6D")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IActivateAudioInterfaceAsyncOperation
    {
        void GetActivateResult(
            out int activateResult,
            [MarshalAs(UnmanagedType.IUnknown)] out object activatedInterface);
    }

    [ComImport]
    [Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioClient
    {
        [PreserveSig]
        int Initialize(int ShareMode, uint StreamFlags, long hnsBufferDuration, long hnsPeriodicity, IntPtr pFormat, IntPtr AudioSessionGuid);
        [PreserveSig]
        int GetBufferSize(out uint pNumBufferFrames);
        [PreserveSig]
        int GetStreamLatency(out long phnsLatency);
        [PreserveSig]
        int GetCurrentPadding(out uint pNumPaddingFrames);
        [PreserveSig]
        int IsFormatSupported(int ShareMode, IntPtr pFormat, out IntPtr ppClosestMatch);
        [PreserveSig]
        int GetMixFormat(out IntPtr ppDeviceFormat);
        [PreserveSig]
        int GetDevicePeriod(out long phnsDefaultDevicePeriod, out long phnsMinimumDevicePeriod);
        [PreserveSig]
        int Start();
        [PreserveSig]
        int Stop();
        [PreserveSig]
        int Reset();
        [PreserveSig]
        int SetEventHandle(IntPtr eventHandle);
        [PreserveSig]
        int GetService(ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object ppv);
    }

    [ComImport]
    [Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioCaptureClient
    {
        [PreserveSig]
        int GetBuffer(out IntPtr ppData, out uint pNumFramesToRead, out uint pdwFlags, out ulong pu64DevicePosition, out ulong pu64QPCPosition);
        [PreserveSig]
        int ReleaseBuffer(uint NumFramesRead);
        [PreserveSig]
        int GetNextPacketSize(out uint pNumFramesInNextPacket);
    }

    private sealed class ActivateAudioInterfaceCompletionHandler : IActivateAudioInterfaceCompletionHandler, IAgileObject
    {
        private readonly TaskCompletionSource<IAudioClient> _tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public void ActivateCompleted(IActivateAudioInterfaceAsyncOperation activateOperation)
        {
            try
            {
                activateOperation.GetActivateResult(out var hr, out var unk);
                if (hr < 0)
                {
                    _tcs.TrySetException(Marshal.GetExceptionForHR(hr) ?? new COMException("Activate failed", hr));
                    return;
                }
                _tcs.TrySetResult((IAudioClient)unk);
            }
            catch (Exception ex)
            {
                _tcs.TrySetException(ex);
            }
        }

        public IAudioClient WaitForAudioClient(TimeSpan timeout)
        {
            if (!_tcs.Task.Wait(timeout))
            {
                throw new TimeoutException("Timed out waiting for WASAPI Process Loopback activation.");
            }
            return _tcs.Task.GetAwaiter().GetResult();
        }
    }
}
