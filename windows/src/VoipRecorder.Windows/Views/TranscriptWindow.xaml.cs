using System.Windows;
using System.Windows.Media;
using VoipRecorder.Core.Models;
using VoipRecorder.Core.Transcript;
using VoipRecorder.Windows.Services;

namespace VoipRecorder.Windows.Views;

public partial class TranscriptWindow : Window
{
    private CallTranscript _transcript;
    private readonly RecordingItem _item;
    private readonly RecordingCoordinator _coordinator;

    public TranscriptWindow(CallTranscript transcript, RecordingItem item, RecordingCoordinator coordinator)
    {
        InitializeComponent();
        _transcript = transcript;
        _item = item;
        _coordinator = coordinator;
        RenderTranscript();
    }

    private void RenderTranscript()
    {
        SubtitleText.Text = $"{_transcript.AudioFilename}  •  {_transcript.LanguageIdentifier}  •  {_transcript.Segments.Count} 段";
        SegmentsList.ItemsSource = _transcript.Segments
            .Select(seg => new SegmentRow(
                CallTranscript.FormatHms(seg.StartSeconds),
                seg.Speaker.ToDisplayName(),
                seg.Text,
                seg.Speaker))
            .ToList();
    }

    private void CopyMarkdown_Click(object sender, RoutedEventArgs e)
    {
        Clipboard.SetText(_transcript.ToMarkdown());
        MessageBox.Show("已複製 Markdown 逐字稿到剪貼簿。", "LineVoIPRecorder", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    private void ExportSrt_Click(object sender, RoutedEventArgs e)
    {
        var srtPath = TranscriptStorage.ExportSrt(_transcript, _item.FilePath);
        _coordinator.RevealInExplorer(srtPath);
    }

    private async void Retranscribe_Click(object sender, RoutedEventArgs e)
    {
        var updated = await _coordinator.TranscribeAsync(_item, force: true);
        if (updated is not null)
        {
            _transcript = updated;
            RenderTranscript();
        }
    }

    private void Close_Click(object sender, RoutedEventArgs e) => Close();

    private sealed class SegmentRow
    {
        public string TimeLabel { get; }
        public string SpeakerLabel { get; }
        public string Text { get; }
        public Brush BadgeBackground { get; }
        public Brush BadgeForeground { get; }

        public SegmentRow(string timeLabel, string speakerLabel, string text, TranscriptSpeaker speaker)
        {
            TimeLabel = timeLabel;
            SpeakerLabel = speakerLabel;
            Text = text;
            (BadgeBackground, BadgeForeground) = speaker switch
            {
                TranscriptSpeaker.Local => (
                    new SolidColorBrush(Color.FromRgb(0xE3, 0xF2, 0xFD)),
                    new SolidColorBrush(Color.FromRgb(0x15, 0x65, 0xC0))),
                TranscriptSpeaker.Remote => (
                    new SolidColorBrush(Color.FromRgb(0xE8, 0xF5, 0xE9)),
                    new SolidColorBrush(Color.FromRgb(0x2E, 0x7D, 0x32))),
                _ => (
                    new SolidColorBrush(Color.FromRgb(0xF3, 0xF4, 0xF6)),
                    new SolidColorBrush(Color.FromRgb(0x4B, 0x55, 0x63)))
            };
        }
    }
}
