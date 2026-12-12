using System.Runtime.InteropServices;

namespace Agy;

// Only duplicate bounded, self-contained clipboard formats. Never deserialize a
// clipboard object or replay the old owner's OLE handles. Windows synthesizes
// CF_BITMAP from a DIB, including when the original bitmap was an HBITMAP.
internal sealed class ClipboardBackup : IDisposable
{
    const uint Bitmap = 2, Dib = 8, DibV5 = 17;
    const long MaxBytes = 128 * 1024 * 1024;
    readonly List<(uint Format, nint Data)> copies = [];
    readonly nint window;

    ClipboardBackup(nint window) => this.window = window;

    [DllImport("user32.dll")] static extern bool OpenClipboard(nint owner);
    [DllImport("user32.dll")] static extern bool CloseClipboard();
    [DllImport("user32.dll", SetLastError = true)] static extern uint EnumClipboardFormats(uint last);
    [DllImport("user32.dll")] static extern nint GetClipboardData(uint format);
    [DllImport("user32.dll")] static extern nint SetClipboardData(uint format, nint data);
    [DllImport("user32.dll")] static extern bool EmptyClipboard();
    [DllImport("kernel32.dll")] static extern nuint GlobalSize(nint data);
    [DllImport("kernel32.dll")] static extern nint GlobalFree(nint data);
    [DllImport("ole32.dll")] static extern nint OleDuplicateData(nint data, uint format, uint flags);

    public static ClipboardBackup? Capture(nint window, uint before)
    {
        if (window == 0 || before == 0 || !OpenClipboard(window)) return null;
        var saved = new ClipboardBackup(window);
        bool ok = false;
        try
        {
            if (Windows.GetClipboardSequenceNumber() != before) return null;
            var formats = new List<uint>();
            uint previous = 0;
            while (true)
            {
                uint id = EnumClipboardFormats(previous);
                if (id == 0)
                {
                    if (Marshal.GetLastPInvokeError() != 0) return null;
                    break;
                }
                if (formats.Count >= 32 || formats.Contains(id)) return null;
                formats.Add(id);
                previous = id;
            }
            if (formats.Contains(Bitmap) && !formats.Contains(Dib) && !formats.Contains(DibV5)) return null;
            long remaining = MaxBytes;
            foreach (uint id in formats)
            {
                if (id == Bitmap) continue;
                if (id is not (1 or 7 or Dib or 13 or 16 or DibV5))
                {
                    if (id < 0xc000) return null;
                    string name = DataFormats.GetFormat((int)id).Name;
                    if (name is "DataObject" or "Ole Private Data") continue;
                    if (name == DataFormats.StringFormat && formats.Contains(13u)) continue;
                    // Chromium can add source markers and a custom MIME map to
                    // copied text. Duplicate the buffers without decoding them.
                    if (name is "Chromium internal source RFH token" or "Chromium internal source URL"
                        or "Chromium Web Custom MIME Data Format")
                    {
                        if (!formats.Contains(13u)) return null;
                    }
                    else if (name is not ("PNG" or "image/png" or "HTML Format" or "Rich Text Format"
                        or "CanIncludeInClipboardHistory" or "CanUploadToCloudClipboard"
                        or "ExcludeClipboardContentFromMonitorProcessing")) return null;
                }
                nint source = GetClipboardData(id);
                if (source == 0) return null;
                nuint size = GlobalSize(source);
                if (size == 0 || size > (nuint)remaining) return null;
                remaining -= (long)size;
                nint data = OleDuplicateData(source, id, 0);
                if (data == 0) return null;
                saved.copies.Add((id, data));
            }
            if (formats.Count != 0 && saved.copies.Count == 0) return null;
            if (Windows.GetClipboardSequenceNumber() != before) return null;
            ok = true;
            return saved;
        }
        finally
        {
            CloseClipboard();
            if (!ok) saved.Dispose();
        }
    }

    // Recheck under the clipboard lock, immediately before changing its contents.
    // A newer copy by the user or another app must always win.
    public bool Restore(uint copied, int expectedPid)
    {
        if (!OpenClipboard(window)) return false;
        try
        {
            if (copied == 0 || Windows.GetClipboardSequenceNumber() != copied ||
                expectedPid <= 0 || Windows.Pid(Windows.GetClipboardOwner()) != expectedPid) return false;
            if (!EmptyClipboard()) return false;
            bool ok = true;
            for (int i = 0; i < copies.Count; i++)
            {
                var (format, data) = copies[i];
                if (SetClipboardData(format, data) != 0)
                    copies[i] = (format, 0); // Ownership transferred to Windows.
                else ok = false;
            }
            return ok;
        }
        finally { CloseClipboard(); }
    }

    public void Dispose()
    {
        foreach (var (_, data) in copies)
            if (data != 0) GlobalFree(data);
        copies.Clear();
    }
}
