using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;
using NAudio.Wave;
using VoipRecorder.Core.Audio;
using VoipRecorder.Core.Detection;
using VoipRecorder.Core.Models;
using VoipRecorder.Core.Transcript;
using VoipRecorder.Windows.Audio;
using VoipRecorder.Windows.Detection;
using VoipRecorder.Windows.Transcript;

namespace VoipRecorder.Windows.Services;

public sealed class RecordingCoordinator : INotifyPropertyChanged, IDisposable
{
    private const int ChunkFrames = 960; // 20 ms at 48 kHz
    private const int MaxQueueFrames = 9_600; // 200 ms drift guard

    private readonly Dispatcher _dispatcher;
    private readonly WindowsProcessDiscovery _discovery = new();
    private readonly LineCallStateMachine _callStateMachine = new();
    private readonly WhisperTranscriberService _transcriber = new();
    private readonly DispatcherTimer _callPollTimer;
    private readonly MediaPlayer _mediaPlayer = new();

    private ProcessLoopbackCapture? _loopbackCapture;
    private MicrophoneWasapiCapture? _micCapture;
    private LockFreeRingBuffer? _remoteRingBuffer;
    private LockFreeRingBuffer? _micRingBuffer;
    private WindowsAudioFileWriter? _fileWriter;
    private Timer? _consumerTimer;
    private readonly object _workerLock = new();
    private int _consumerTick;
    private bool _recordingStartedByAutoDetect;

    private RecordingConfiguration _configuration = new();
    private bool _isRecording;
    private double _elapsedSeconds;
    private AudioLevels _levels;
    private LineCallStatus _lineCallStatus = LineCallStatus.NotRunning;
    private string? _transcribingFilePath;
    private string? _transcriptionStatusText;
    private string? _playingFilePath;

    public event PropertyChangedEventHandler? PropertyChanged;

    public RecordingCoordinator(Dispatcher dispatcher)
    {
        _dispatcher = dispatcher;
        _mediaPlayer.MediaEnded += (_, _) => _dispatcher.BeginInvoke(StopPlayback);

        _callPollTimer = new DispatcherTimer(DispatcherPriority.Background, _dispatcher)
        {
            Interval = TimeSpan.FromMilliseconds(500)
        };
        _callPollTimer.Tick += (_, _) => PollLineCallStatus();
        _callPollTimer.Start();

        RefreshProcesses();
        RefreshRecordings();
    }

    public ObservableCollection<RecordingTargetOption> TargetOptions { get; } = new();
    public ObservableCollection<RecordingItemViewModel> Recordings { get; } = new();

    public RecordingConfiguration Configuration
    {
        get => _configuration;
        set
        {
            if (!Equals(_configuration, value))
            {
                _configuration = value;
                OnPropertyChanged();
            }
        }
    }

    public bool IsRecording
    {
        get => _isRecording;
        private set
        {
            if (_isRecording != value)
            {
                _isRecording = value;
                OnPropertyChanged();
                OnPropertyChanged(nameof(RecordButtonText));
                OnPropertyChanged(nameof(CanChangeRecordingOptions));
            }
        }
    }

    public bool CanChangeRecordingOptions => !IsRecording;
    public string RecordButtonText => IsRecording ? "停止錄音" : "開始錄音";

    public double ElapsedSeconds
    {
        get => _elapsedSeconds;
        private set
        {
            if (Math.Abs(_elapsedSeconds - value) > 0.05)
            {
                _elapsedSeconds = value;
                OnPropertyChanged();
                OnPropertyChanged(nameof(ElapsedFormatted));
            }
        }
    }

    public string ElapsedFormatted => TimeSpan.FromSeconds(Math.Max(0, ElapsedSeconds)).ToString(@"hh\:mm\:ss");

    public AudioLevels Levels
    {
        get => _levels;
        private set
        {
            _levels = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(LocalMicPercent));
            OnPropertyChanged(nameof(RemoteAudioPercent));
        }
    }

    public int LocalMicPercent => Configuration.IncludeMicrophone ? (int)(Levels.LocalMic * 100) : 0;
    public int RemoteAudioPercent => (int)(Levels.RemoteAudio * 100);

    public LineCallStatus LineCallStatus
    {
        get => _lineCallStatus;
        private set
        {
            if (!Equals(_lineCallStatus, value))
            {
                _lineCallStatus = value;
                OnPropertyChanged();
                OnPropertyChanged(nameof(LineStatusText));
            }
        }
    }

    public string LineStatusText => LineCallStatus.DisplayName;

    public string? TranscribingFilePath
    {
        get => _transcribingFilePath;
        private set
        {
            _transcribingFilePath = value;
            OnPropertyChanged();
            RefreshRecordings();
        }
    }

    public string? TranscriptionStatusText
    {
        get => _transcriptionStatusText;
        private set
        {
            _transcriptionStatusText = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(IsTranscribing));
        }
    }

    public bool IsTranscribing => !string.IsNullOrEmpty(TranscriptionStatusText);

    public void RefreshProcesses()
    {
        var previousSelected = Configuration.Target;
        var processes = _discovery.ListAudioProcesses();

        TargetOptions.Clear();
        TargetOptions.Add(new RecordingTargetOption(RecordingTarget.Line));
        TargetOptions.Add(new RecordingTargetOption(RecordingTarget.SystemAudio));
        foreach (var proc in processes)
        {
            TargetOptions.Add(new RecordingTargetOption(RecordingTarget.ForProcess(proc)));
        }

        // Preserve selection when possible
        var matched = TargetOptions.FirstOrDefault(o =>
            o.Target.Kind == previousSelected.Kind
            && o.Target.Process?.Pid == previousSelected.Process?.Pid);
        if (matched is not null)
        {
            Configuration = Configuration with { Target = matched.Target };
        }
        else if (previousSelected.Kind == RecordingTargetKind.Process)
        {
            Configuration = Configuration with { Target = RecordingTarget.Line };
        }

        PollLineCallStatus();
    }

    public void RefreshRecordings()
    {
        var dir = Configuration.OutputDirectory;
        if (!Directory.Exists(dir))
        {
            Recordings.Clear();
            OnPropertyChanged(nameof(RecordingsHeader));
            return;
        }

        var files = Directory.EnumerateFiles(dir)
            .Where(f => f.EndsWith(".m4a", StringComparison.OrdinalIgnoreCase)
                     || f.EndsWith(".wav", StringComparison.OrdinalIgnoreCase))
            .Select(path =>
            {
                var info = new FileInfo(path);
                var duration = ReadDuration(path);
                var hasTranscript = File.Exists(TranscriptStorage.GetJsonPath(path));
                return new RecordingItem(
                    FilePath: path,
                    FileName: info.Name,
                    CreatedAt: info.CreationTimeUtc,
                    Duration: duration,
                    FileSizeBytes: info.Length,
                    HasTranscript: hasTranscript);
            })
            .OrderByDescending(r => r.CreatedAt)
            .ToList();

        Recordings.Clear();
        foreach (var item in files)
        {
            Recordings.Add(new RecordingItemViewModel(
                item,
                isPlaying: string.Equals(_playingFilePath, item.FilePath, StringComparison.OrdinalIgnoreCase),
                isTranscribing: string.Equals(_transcribingFilePath, item.FilePath, StringComparison.OrdinalIgnoreCase)));
        }
        OnPropertyChanged(nameof(RecordingsHeader));
    }

    public string RecordingsHeader => $"已儲存錄音 ({Recordings.Count})";

    public void StartRecording(bool autoTriggered = false)
    {
        if (IsRecording)
        {
            return;
        }

        var (targetPid, includeTree) = ResolveLoopbackTarget(Configuration.Target);

        var remoteRb = new LockFreeRingBuffer(48_000 * 4);
        var micRb = new LockFreeRingBuffer(48_000 * 4);
        var loopback = new ProcessLoopbackCapture();
        MicrophoneWasapiCapture? mic = null;
        WindowsAudioFileWriter? writer = null;

        try
        {
            writer = new WindowsAudioFileWriter(
                Configuration.OutputDirectory,
                Configuration.Target.FilePrefix,
                Configuration.ChannelMode,
                Configuration.FileFormat);

            loopback.Start(targetPid, includeTree, remoteRb);
            if (Configuration.IncludeMicrophone)
            {
                mic = new MicrophoneWasapiCapture();
                mic.Start(micRb);
            }

            lock (_workerLock)
            {
                _remoteRingBuffer = remoteRb;
                _micRingBuffer = micRb;
                _loopbackCapture = loopback;
                _micCapture = mic;
                _fileWriter = writer;
                _consumerTick = 0;
                _consumerTimer = new Timer(_ => DrainAndWrite(), null, 20, 20);
            }

            _recordingStartedByAutoDetect = autoTriggered;
            IsRecording = true;
            ElapsedSeconds = 0;
            Levels = default;
        }
        catch (Exception ex)
        {
            mic?.Dispose();
            loopback.Dispose();
            writer?.Dispose();
            MessageBox.Show($"無法開始錄音：{ex.Message}", "LineVoIPRecorder", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    public void StopRecording()
    {
        string? savedPath = null;
        lock (_workerLock)
        {
            if (!IsRecording && _fileWriter is null)
            {
                return;
            }

            _consumerTimer?.Dispose();
            _consumerTimer = null;

            _micCapture?.Stop();
            _micCapture?.Dispose();
            _micCapture = null;

            _loopbackCapture?.Stop();
            _loopbackCapture?.Dispose();
            _loopbackCapture = null;

            FlushRemainingLocked();
            savedPath = _fileWriter?.Finish();
            _fileWriter = null;
            _remoteRingBuffer = null;
            _micRingBuffer = null;
        }

        IsRecording = false;
        _recordingStartedByAutoDetect = false;
        Levels = default;
        RefreshRecordings();

        if (Configuration.AutoTranscribeAfterRecording && !string.IsNullOrEmpty(savedPath))
        {
            var item = Recordings.FirstOrDefault(r => string.Equals(r.Item.FilePath, savedPath, StringComparison.OrdinalIgnoreCase));
            if (item is not null)
            {
                _ = TranscribeAsync(item.Item, force: true);
            }
        }
    }

    public async Task<CallTranscript?> TranscribeAsync(RecordingItem item, bool force = false)
    {
        if (!force)
        {
            var cached = TranscriptStorage.Load(item.FilePath);
            if (cached is not null)
            {
                return cached;
            }
        }

        if (TranscribingFilePath is not null)
        {
            MessageBox.Show("目前已有另一份錄音正在轉錄，請稍候完成。", "LineVoIPRecorder", MessageBoxButton.OK, MessageBoxImage.Information);
            return null;
        }

        TranscribingFilePath = item.FilePath;
        TranscriptionStatusText = $"準備轉錄 {item.FileName}...";

        try
        {
            var transcript = await Task.Run(() => _transcriber.TranscribeAsync(
                item.FilePath,
                Configuration.TranscriptLanguage,
                Configuration.WhisperModel,
                status => _dispatcher.BeginInvoke(() => TranscriptionStatusText = status)));

            RefreshRecordings();
            return transcript;
        }
        catch (Exception ex)
        {
            MessageBox.Show($"語音轉文字失敗：{ex.Message}", "LineVoIPRecorder", MessageBoxButton.OK, MessageBoxImage.Error);
            return null;
        }
        finally
        {
            TranscribingFilePath = null;
            TranscriptionStatusText = null;
        }
    }

    public void TogglePlayback(RecordingItem item)
    {
        if (string.Equals(_playingFilePath, item.FilePath, StringComparison.OrdinalIgnoreCase))
        {
            StopPlayback();
            return;
        }

        StopPlayback();
        try
        {
            _mediaPlayer.Open(new Uri(item.FilePath));
            _mediaPlayer.Play();
            _playingFilePath = item.FilePath;
            RefreshRecordings();
        }
        catch (Exception ex)
        {
            MessageBox.Show($"無法播放檔案：{ex.Message}", "LineVoIPRecorder", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    public void StopPlayback()
    {
        _mediaPlayer.Stop();
        _mediaPlayer.Close();
        _playingFilePath = null;
        RefreshRecordings();
    }

    public void RevealInExplorer(string filePath)
    {
        if (File.Exists(filePath))
        {
            Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{filePath}\"") { UseShellExecute = true });
        }
    }

    public void OpenOutputDirectory()
    {
        Directory.CreateDirectory(Configuration.OutputDirectory);
        Process.Start(new ProcessStartInfo("explorer.exe", $"\"{Configuration.OutputDirectory}\"") { UseShellExecute = true });
    }

    public void DeleteRecording(RecordingItem item)
    {
        if (string.Equals(_playingFilePath, item.FilePath, StringComparison.OrdinalIgnoreCase))
        {
            StopPlayback();
        }

        try
        {
            if (File.Exists(item.FilePath))
            {
                File.Delete(item.FilePath);
            }
            TranscriptStorage.DeleteSidecars(item.FilePath);
            RefreshRecordings();
        }
        catch (Exception ex)
        {
            MessageBox.Show($"無法刪除檔案：{ex.Message}", "LineVoIPRecorder", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    public void Dispose()
    {
        _callPollTimer.Stop();
        StopPlayback();
        StopRecording();
    }

    private (int TargetPid, bool IncludeTree) ResolveLoopbackTarget(RecordingTarget target)
    {
        switch (target.Kind)
        {
            case RecordingTargetKind.Line:
                var processes = _discovery.ListAudioProcesses();
                var activeLine = processes.FirstOrDefault(p => p.IsLineProcess && p.IsRunning)
                    ?? processes.FirstOrDefault(p => p.IsLineProcess);
                if (activeLine is null)
                {
                    throw new InvalidOperationException("找不到運行中的 LINE.exe，請先開啟 LINE 或切換為「全部系統音訊」。");
                }
                return (activeLine.Pid, true);

            case RecordingTargetKind.Process when target.Process is not null:
                return (target.Process.Pid, true);

            default:
                return (Environment.ProcessId, false);
        }
    }

    private void PollLineCallStatus()
    {
        var processes = _discovery.ListAudioProcesses();
        var isLineRunning = _discovery.IsLineAppRunning();
        var (status, transition) = _callStateMachine.Evaluate(processes, isLineRunning, DateTimeOffset.UtcNow);
        LineCallStatus = status;

        if (!Configuration.AutoRecordOnLineCall || transition is null)
        {
            return;
        }

        if (transition == true && !IsRecording && Configuration.Target.Kind == RecordingTargetKind.Line)
        {
            StartRecording(autoTriggered: true);
        }
        else if (transition == false && IsRecording && _recordingStartedByAutoDetect)
        {
            StopRecording();
        }
    }

    private void DrainAndWrite()
    {
        lock (_workerLock)
        {
            if (_fileWriter is null || _remoteRingBuffer is null || _micRingBuffer is null)
            {
                return;
            }

            var includeMic = Configuration.IncludeMicrophone;
            if (_remoteRingBuffer.AvailableToRead > MaxQueueFrames)
            {
                _remoteRingBuffer.DropOldest(_remoteRingBuffer.AvailableToRead - ChunkFrames * 2);
            }
            if (includeMic && _micRingBuffer.AvailableToRead > MaxQueueFrames)
            {
                _micRingBuffer.DropOldest(_micRingBuffer.AvailableToRead - ChunkFrames * 2);
            }

            var remoteAvail = _remoteRingBuffer.AvailableToRead;
            var micAvail = includeMic ? _micRingBuffer.AvailableToRead : 0;
            var frames = Math.Min(ChunkFrames, Math.Max(remoteAvail, micAvail));
            if (frames <= 0)
            {
                return;
            }

            var remote = new float[frames];
            var remoteRead = _remoteRingBuffer.Read(remote.AsSpan(0, Math.Min(frames, remoteAvail)));

            var local = new float[frames];
            if (includeMic)
            {
                _micRingBuffer.Read(local.AsSpan(0, Math.Min(frames, micAvail)));
            }

            _fileWriter.Write(local, remote);
            _consumerTick++;
            if (_consumerTick % 3 == 0)
            {
                var duration = _fileWriter.DurationSeconds;
                var lv = new AudioLevels(
                    includeMic ? AudioMixer.ComputeNormalizedLevel(local) : 0f,
                    AudioMixer.ComputeNormalizedLevel(remote));
                _dispatcher.BeginInvoke(() =>
                {
                    if (IsRecording)
                    {
                        ElapsedSeconds = duration;
                        Levels = lv;
                    }
                });
            }
        }
    }

    private void FlushRemainingLocked()
    {
        if (_fileWriter is null || _remoteRingBuffer is null || _micRingBuffer is null)
        {
            return;
        }

        var includeMic = Configuration.IncludeMicrophone;
        while (_remoteRingBuffer.AvailableToRead > 0 || (includeMic && _micRingBuffer.AvailableToRead > 0))
        {
            var remoteAvail = _remoteRingBuffer.AvailableToRead;
            var micAvail = includeMic ? _micRingBuffer.AvailableToRead : 0;
            var frames = Math.Min(ChunkFrames, Math.Max(remoteAvail, micAvail));
            if (frames <= 0) break;

            var remote = new float[frames];
            _remoteRingBuffer.Read(remote.AsSpan(0, Math.Min(frames, remoteAvail)));

            var local = new float[frames];
            if (includeMic)
            {
                _micRingBuffer.Read(local.AsSpan(0, Math.Min(frames, micAvail)));
            }
            _fileWriter.Write(local, remote);
        }
    }

    private static TimeSpan ReadDuration(string path)
    {
        if (Path.GetExtension(path).Equals(".wav", StringComparison.OrdinalIgnoreCase))
        {
            return TimeSpan.FromSeconds(AudioChannelSplitter.ReadWavDurationSeconds(path));
        }

        try
        {
            using var reader = new MediaFoundationReader(path);
            return reader.TotalTime;
        }
        catch
        {
            return TimeSpan.Zero;
        }
    }

    private void OnPropertyChanged([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

public sealed class RecordingTargetOption
{
    public RecordingTarget Target { get; }
    public string DisplayName => Target.DisplayName;

    public RecordingTargetOption(RecordingTarget target)
    {
        Target = target;
    }

    public override string ToString() => DisplayName;
}

public sealed class RecordingItemViewModel
{
    public RecordingItem Item { get; }
    public bool IsPlaying { get; }
    public bool IsTranscribing { get; }

    public string FileName => Item.FileName;
    public bool HasTranscript => Item.HasTranscript;
    public string PlayButtonLabel => IsPlaying ? "停止" : "播放";
    public string TranscriptButtonLabel => HasTranscript ? "檢視逐字稿" : "語音轉文字";
    public string MetadataText => $"{Item.Duration:hh\\:mm\\:ss}  •  {FormatBytes(Item.FileSizeBytes)}";

    public RecordingItemViewModel(RecordingItem item, bool isPlaying, bool isTranscribing)
    {
        Item = item;
        IsPlaying = isPlaying;
        IsTranscribing = isTranscribing;
    }

    private static string FormatBytes(long bytes)
    {
        if (bytes >= 1024 * 1024) return $"{bytes / (1024.0 * 1024.0):F1} MB";
        if (bytes >= 1024) return $"{bytes / 1024.0:F0} KB";
        return $"{bytes} B";
    }
}
