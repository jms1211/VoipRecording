using VoipRecorder.Core.Models;

namespace VoipRecorder.Core.Detection;

/// <summary>
/// Deterministic debounced state machine for detecting active LINE VoIP calls on Windows.
/// </summary>
public sealed class LineCallStateMachine
{
    public TimeSpan StartDebounce { get; }
    public TimeSpan StopDebounce { get; }

    public LineCallStatus Status { get; private set; } = LineCallStatus.NotRunning;
    private DateTimeOffset? _activeSince;
    private DateTimeOffset? _inactiveSince;

    public LineCallStateMachine(TimeSpan? startDebounce = null, TimeSpan? stopDebounce = null)
    {
        StartDebounce = startDebounce ?? TimeSpan.FromSeconds(1.5);
        StopDebounce = stopDebounce ?? TimeSpan.FromSeconds(3.0);
    }

    /// <summary>
    /// Evaluates current LINE process states and returns updated status plus optional call transition
    /// (<c>true</c> = call started, <c>false</c> = call ended, <c>null</c> = unchanged).
    /// </summary>
    public (LineCallStatus Status, bool? CallTransition) Evaluate(
        IReadOnlyList<AudioProcessInfo> processes,
        bool isLineAppRunning,
        DateTimeOffset now)
    {
        var lineProcesses = processes.Where(p => p.IsLineProcess).ToList();

        if (!isLineAppRunning && lineProcesses.Count == 0)
        {
            var wasInCall = Status.Kind == LineCallStateKind.InCall;
            Status = LineCallStatus.NotRunning;
            _activeSince = null;
            _inactiveSince = null;
            return (Status, wasInCall ? false : null);
        }

        var activeCallProcesses = lineProcesses
            .Where(p => p.IsRunningInput && (p.IsRunningOutput || p.IsRunning))
            .ToList();

        var isCallSignalActive = activeCallProcesses.Count > 0;

        if (isCallSignalActive)
        {
            _inactiveSince = null;
            if (Status.Kind == LineCallStateKind.InCall)
            {
                Status = LineCallStatus.InCall(activeCallProcesses.Count);
                return (Status, null);
            }

            if (_activeSince is { } start)
            {
                if (now - start >= StartDebounce)
                {
                    Status = LineCallStatus.InCall(activeCallProcesses.Count);
                    return (Status, true);
                }
            }
            else
            {
                _activeSince = now;
            }

            Status = LineCallStatus.Idle;
            return (Status, null);
        }

        _activeSince = null;
        if (Status.Kind == LineCallStateKind.InCall)
        {
            if (_inactiveSince is { } stopStart)
            {
                if (now - stopStart >= StopDebounce)
                {
                    Status = LineCallStatus.Idle;
                    _inactiveSince = null;
                    return (Status, false);
                }
            }
            else
            {
                _inactiveSince = now;
            }

            return (Status, null);
        }

        Status = LineCallStatus.Idle;
        return (Status, null);
    }
}
