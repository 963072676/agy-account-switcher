using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Agy;

// All logged data is typed. Never accept URLs, UI labels, profile data, account
// strings, exceptions or authentication parameters at the logging boundary.
internal enum SwitchEvent
{
    Start, DesktopTrusted, ChromeTrusted, DesktopReadFailed, DesktopAction, DesktopInvoked,
    ClipboardPreflight, Clipboard, Request, BrowserLaunched, NoWindow, MultipleWindows, WindowChanged, WaitingForeground,
    OwnerChanged, InspectDocument, BrowserReadFailed, BrowserPage, NotBound, InvalidTabs, SignatureRejected,
    SignatureVerified, Decision, RecheckFailed, Invoked, InvokeFailed, Complete, Cancelled, Failed, Timeout
}

internal sealed class SwitchLog : IDisposable
{
    internal sealed record Entry(SwitchEvent Event, Step? Phase = null, ActionKind? Action = null,
        NativeCheck? Native = null, BrowserCheck? Check = null, bool? AutoConfirm = null,
        bool? Bound = null, bool? Selected = null, bool? Stopped = null, bool? Success = null,
        bool? TargetMatched = null, int? Windows = null, int? Tabs = null, PageFacts? Page = null,
        int? ErrorCode = null, ReadFailure? Failure = null, int? Documents = null, int? Matches = null,
        DocumentKind? Document = null, bool? Foreground = null, LoginIssue? Issue = null);
    static readonly JsonSerializerOptions Options = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Converters = { new JsonStringEnumConverter() }
    };

    readonly FileStream? stream;
    readonly Stopwatch clock = Stopwatch.StartNew();
    readonly Dictionary<SwitchEvent, Entry> last = [];
    int lines;

    internal SwitchLog(bool enabled)
    {
        if (!enabled) return;
        try
        {
            var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "AgyAccountSwitcher", "logs");
            Directory.CreateDirectory(dir);
            if (File.GetAttributes(dir).HasFlag(FileAttributes.ReparsePoint)) return;
            var now = DateTime.UtcNow;
            string file = Path.Combine(dir, $"switch-{now:yyyyMMdd-HHmmss-fff}-{Guid.NewGuid():N}.jsonl");
            stream = new FileStream(file, FileMode.CreateNew, FileAccess.Write, FileShare.Read);
            foreach (var old in new DirectoryInfo(dir).EnumerateFiles("switch-*.jsonl")
                .Where(f => !f.Attributes.HasFlag(FileAttributes.ReparsePoint) &&
                    System.Text.RegularExpressions.Regex.IsMatch(f.Name, @"^switch-\d{8}-\d{6}-\d{3}-[0-9a-f]{32}\.jsonl$"))
                .OrderByDescending(f => f.Name).Skip(20)) old.Delete();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    internal void Write(Entry item)
    {
        if (stream == null) return;
        bool terminal = item.Event is SwitchEvent.Complete or SwitchEvent.Cancelled or SwitchEvent.Failed or SwitchEvent.Timeout;
        if (lines >= 512 && !terminal) return;
        if (item.Event is SwitchEvent.InspectDocument or SwitchEvent.BrowserReadFailed or SwitchEvent.DesktopReadFailed
            or SwitchEvent.WaitingForeground or SwitchEvent.DesktopAction or SwitchEvent.NoWindow or SwitchEvent.BrowserPage
            or SwitchEvent.Decision)
        {
            if (last.GetValueOrDefault(item.Event) == item) return;
            last[item.Event] = item;
        }
        try
        {
            var row = new { utc = DateTime.UtcNow, ms = clock.ElapsedMilliseconds, data = item };
            JsonSerializer.Serialize(stream, row, Options);
            stream.WriteByte((byte)'\n');
            stream.Flush();
            lines++;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    public void Dispose()
    {
        try { stream?.Dispose(); }
        catch (IOException) { }
    }
}
