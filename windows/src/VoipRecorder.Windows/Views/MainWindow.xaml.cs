using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using VoipRecorder.Core.Models;
using VoipRecorder.Windows.Services;

namespace VoipRecorder.Windows.Views;

public partial class MainWindow : Window
{
    private readonly RecordingCoordinator _coordinator;
    private bool _initializing = true;

    public MainWindow()
    {
        Resources.Add("BooleanToVisibilityConverter", new BooleanToVisibilityConverter());
        InitializeComponent();

        _coordinator = new RecordingCoordinator(Dispatcher);
        DataContext = _coordinator;
        _coordinator.PropertyChanged += Coordinator_PropertyChanged;

        PopulatePickers();
        _initializing = false;
    }

    protected override void OnClosed(EventArgs e)
    {
        _coordinator.Dispose();
        base.OnClosed(e);
    }

    private void PopulatePickers()
    {
        TargetCombo.SelectedIndex = 0;

        ChannelModeCombo.ItemsSource = new[]
        {
            new ComboItem<RecordingChannelMode>(RecordingChannelMode.DualChannelStereo, "雙軌分聲道 (左:我 / 右:對方)"),
            new ComboItem<RecordingChannelMode>(RecordingChannelMode.MixedMono, "混音單聲道")
        };
        ChannelModeCombo.DisplayMemberPath = nameof(ComboItem<RecordingChannelMode>.Label);
        ChannelModeCombo.SelectedIndex = 0;

        FileFormatCombo.ItemsSource = new[]
        {
            new ComboItem<RecordingFileFormat>(RecordingFileFormat.M4a, "M4A (AAC 128kbps)"),
            new ComboItem<RecordingFileFormat>(RecordingFileFormat.Wav, "WAV (16-bit PCM)")
        };
        FileFormatCombo.DisplayMemberPath = nameof(ComboItem<RecordingFileFormat>.Label);
        FileFormatCombo.SelectedIndex = 0;

        WhisperModelCombo.ItemsSource = Enum.GetValues<WhisperModelSize>()
            .Select(m => new ComboItem<WhisperModelSize>(m, m.ToDisplayName()))
            .ToArray();
        WhisperModelCombo.DisplayMemberPath = nameof(ComboItem<WhisperModelSize>.Label);
        WhisperModelCombo.SelectedIndex = 1; // Base

        LanguageCombo.ItemsSource = Enum.GetValues<TranscriptLanguage>()
            .Select(l => new ComboItem<TranscriptLanguage>(l, l.ToDisplayName()))
            .ToArray();
        LanguageCombo.DisplayMemberPath = nameof(ComboItem<TranscriptLanguage>.Label);
        LanguageCombo.SelectedIndex = 0; // Zh
    }

    private void Coordinator_PropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(RecordingCoordinator.IsRecording))
        {
            RecordingDurationText.Visibility = _coordinator.IsRecording ? Visibility.Visible : Visibility.Collapsed;
            RecordButton.Background = _coordinator.IsRecording
                ? new SolidColorBrush(Color.FromRgb(0xD3, 0x2F, 0x2F))
                : new SolidColorBrush(Color.FromRgb(0x19, 0x76, 0xD2));
        }
    }

    private void RefreshButton_Click(object sender, RoutedEventArgs e)
    {
        _coordinator.RefreshProcesses();
        _coordinator.RefreshRecordings();
    }

    private void RecordButton_Click(object sender, RoutedEventArgs e)
    {
        if (_coordinator.IsRecording)
        {
            _coordinator.StopRecording();
        }
        else
        {
            _coordinator.StartRecording();
        }
    }

    private void TargetCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        if (TargetCombo.SelectedItem is RecordingTargetOption opt)
        {
            _coordinator.Configuration = _coordinator.Configuration with { Target = opt.Target };
        }
    }

    private void ChannelModeCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        if (ChannelModeCombo.SelectedItem is ComboItem<RecordingChannelMode> item)
        {
            _coordinator.Configuration = _coordinator.Configuration with { ChannelMode = item.Value };
        }
    }

    private void FileFormatCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        if (FileFormatCombo.SelectedItem is ComboItem<RecordingFileFormat> item)
        {
            _coordinator.Configuration = _coordinator.Configuration with { FileFormat = item.Value };
        }
    }

    private void WhisperModelCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        if (WhisperModelCombo.SelectedItem is ComboItem<WhisperModelSize> item)
        {
            _coordinator.Configuration = _coordinator.Configuration with { WhisperModel = item.Value };
        }
    }

    private void LanguageCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        if (LanguageCombo.SelectedItem is ComboItem<TranscriptLanguage> item)
        {
            _coordinator.Configuration = _coordinator.Configuration with { TranscriptLanguage = item.Value };
        }
    }

    private void OptionCheck_Changed(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _coordinator.Configuration = _coordinator.Configuration with
        {
            IncludeMicrophone = IncludeMicCheck.IsChecked == true,
            AutoRecordOnLineCall = AutoRecordCheck.IsChecked == true,
            AutoTranscribeAfterRecording = AutoTranscribeCheck.IsChecked == true
        };
    }

    private void OpenFolderButton_Click(object sender, RoutedEventArgs e) =>
        _coordinator.OpenOutputDirectory();

    private void PlayItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: RecordingItemViewModel vm })
        {
            _coordinator.TogglePlayback(vm.Item);
        }
    }

    private async void TranscribeItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: RecordingItemViewModel vm })
        {
            return;
        }

        var transcript = await _coordinator.TranscribeAsync(vm.Item);
        if (transcript is not null)
        {
            var win = new TranscriptWindow(transcript, vm.Item, _coordinator) { Owner = this };
            win.ShowDialog();
        }
    }

    private void RevealItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: RecordingItemViewModel vm })
        {
            _coordinator.RevealInExplorer(vm.Item.FilePath);
        }
    }

    private void DeleteItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: RecordingItemViewModel vm })
        {
            _coordinator.DeleteRecording(vm.Item);
        }
    }

    private sealed record ComboItem<T>(T Value, string Label);
}
