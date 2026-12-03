using System.Runtime.InteropServices;
using System.Windows;
using VoipRecorder.Windows.Detection;
using VoipRecorder.Windows.Views;

namespace VoipRecorder.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        if (e.Args.Contains("--check-env", StringComparer.OrdinalIgnoreCase))
        {
            RunDiagnostics();
            Shutdown(0);
            return;
        }

        base.OnStartup(e);
        var window = new MainWindow();
        MainWindow = window;
        window.Show();
    }

    private static void RunDiagnostics()
    {
        AttachConsole(-1);
        Console.WriteLine("LineVoIPRecorder Windows Environment Check");
        Console.WriteLine($"OS: {Environment.OSVersion}");
        var (outDev, inDev) = WindowsProcessDiscovery.GetDefaultDeviceNames();
        Console.WriteLine($"Default Output: {outDev ?? "(none)"}");
        Console.WriteLine($"Default Input: {inDev ?? "(none)"}");

        var discovery = new WindowsProcessDiscovery();
        Console.WriteLine($"LINE App Running: {discovery.IsLineAppRunning()}");
        var processes = discovery.ListAudioProcesses();
        Console.WriteLine($"Audio Processes ({processes.Count}):");
        foreach (var proc in processes)
        {
            Console.WriteLine($"  - {proc.Name} | pid={proc.Pid} | running={proc.IsRunning} | in={proc.IsRunningInput} | out={proc.IsRunningOutput}");
        }
    }

    [DllImport("kernel32.dll")]
    private static extern bool AttachConsole(int dwProcessId);
}
