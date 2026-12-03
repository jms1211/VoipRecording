using System.Diagnostics;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;
using VoipRecorder.Core.Models;

namespace VoipRecorder.Windows.Detection;

/// <summary>
/// Discovers active audio processes and LINE VoIP call sessions on Windows via WASAPI AudioSessionManager.
/// </summary>
public sealed class WindowsProcessDiscovery
{
    public IReadOnlyList<AudioProcessInfo> ListAudioProcesses()
    {
        var myPid = Environment.ProcessId;
        var inputActivePids = new HashSet<int>();
        var outputActivePids = new HashSet<int>();
        var allSessionPids = new HashSet<int>();

        CollectActiveSessionPids(DataFlow.Capture, inputActivePids, allSessionPids);
        CollectActiveSessionPids(DataFlow.Render, outputActivePids, allSessionPids);

        var candidatePids = new HashSet<int>(allSessionPids);
        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                if (AudioProcessInfo.IsLineExecutable(proc.ProcessName))
                {
                    candidatePids.Add(proc.Id);
                }
            }
            catch
            {
            }
            finally
            {
                proc.Dispose();
            }
        }

        var results = new List<AudioProcessInfo>();
        foreach (var pid in candidatePids)
        {
            if (pid <= 0 || pid == myPid)
            {
                continue;
            }

            try
            {
                using var proc = Process.GetProcessById(pid);
                var name = proc.ProcessName;
                var inActive = inputActivePids.Contains(pid);
                var outActive = outputActivePids.Contains(pid);

                results.Add(new AudioProcessInfo(
                    Pid: pid,
                    Name: name,
                    ExecutableName: $"{name}.exe",
                    IsRunning: inActive || outActive,
                    IsRunningInput: inActive,
                    IsRunningOutput: outActive
                ));
            }
            catch
            {
            }
        }

        return results
            .OrderByDescending(p => p.IsLineProcess)
            .ThenByDescending(p => p.IsRunning)
            .ThenBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    public bool IsLineAppRunning()
    {
        return Process.GetProcesses().Any(p =>
        {
            try
            {
                return AudioProcessInfo.IsLineExecutable(p.ProcessName);
            }
            catch
            {
                return false;
            }
            finally
            {
                p.Dispose();
            }
        });
    }

    public static (string? OutputName, string? InputName) GetDefaultDeviceNames()
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            string? outName = null;
            string? inName = null;
            try
            {
                using var outDev = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Communications);
                outName = outDev.FriendlyName;
            }
            catch { }

            try
            {
                using var inDev = enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications);
                inName = inDev.FriendlyName;
            }
            catch { }

            return (outName, inName);
        }
        catch
        {
            return (null, null);
        }
    }

    private static void CollectActiveSessionPids(DataFlow flow, HashSet<int> activePids, HashSet<int> allPids)
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            using var device = enumerator.GetDefaultAudioEndpoint(flow, Role.Multimedia);
            var sessionManager = device.AudioSessionManager;
            var sessions = sessionManager.Sessions;
            for (var i = 0; i < sessions.Count; i++)
            {
                var session = sessions[i];
                var pid = (int)session.GetProcessID;
                if (pid <= 0) continue;
                allPids.Add(pid);
                if (session.State == AudioSessionState.AudioSessionStateActive)
                {
                    activePids.Add(pid);
                }
            }
        }
        catch
        {
        }
    }
}
