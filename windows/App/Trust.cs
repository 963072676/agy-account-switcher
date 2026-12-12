using System.Diagnostics;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;

namespace Agy;

internal enum ReadFailure { Unspecified, NoDocument, AddressPending, NoBinding, AmbiguousDocument, TreeLimit, StaleControl, UnsupportedControl, Com }
internal sealed class Problem(string message, ReadFailure failure = ReadFailure.Unspecified, int? docs = null,
    int? matches = null, string? tab = null) : Exception(message)
{
    public ReadFailure Failure { get; } = failure;
    public int? Documents { get; } = docs;
    public int? Matches { get; } = matches;
    public string? Tab { get; } = tab;
}

internal static class Trust
{
    [StructLayout(LayoutKind.Sequential)]
    struct FileInfo
    {
        public uint Size;
        public nint Path, Handle, KnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct TrustData
    {
        public uint Size;
        public nint Policy, Client;
        public uint Ui, Revocation, Choice;
        public nint File;
        public uint Action;
        public nint State, Url;
        public uint Flags, Context;
        public nint Settings;
    }

    [DllImport("wintrust.dll", ExactSpelling = true)]
    static extern int WinVerifyTrust(nint hwnd, ref Guid action, ref TrustData data);
    [DllImport("wintrust.dll", ExactSpelling = true)]
    static extern nint WTHelperProvDataFromStateData(nint state);
    [DllImport("wintrust.dll", ExactSpelling = true)]
    static extern nint WTHelperGetProvSignerFromChain(nint data, uint signer, int counter, uint index);
    [DllImport("wintrust.dll", ExactSpelling = true)]
    static extern nint WTHelperGetProvCertFromChain(nint signer, uint index);
    [DllImport("crypt32.dll", CharSet = CharSet.Unicode)]
    static extern uint CertGetNameStringW(nint cert, uint type, uint flags,
        [MarshalAs(UnmanagedType.LPStr)] string oid, StringBuilder name, uint count);

    // Read the leaf from the chain verified by Windows, not an unrelated certificate in the file.
    public static bool Google(string path)
    {
        Guid policy = new("00AAC56B-CD44-11D0-8CC2-00C04FC295EE");
        var file = new FileInfo { Size = (uint)Marshal.SizeOf<FileInfo>(), Path = Marshal.StringToCoTaskMemUni(path) };
        var data = new TrustData
        {
            Size = (uint)Marshal.SizeOf<TrustData>(),
            Ui = 2,
            Choice = 1,
            Action = 1,
            File = Marshal.AllocHGlobal(Marshal.SizeOf<FileInfo>()),
            Flags = 0x1000
        };
        try
        {
            Marshal.StructureToPtr(file, data.File, false);
            if (WinVerifyTrust(-1, ref policy, ref data) != 0 || data.State == 0) return false;
            nint provider = WTHelperProvDataFromStateData(data.State);
            if (provider == 0) return false;
            nint signer = WTHelperGetProvSignerFromChain(provider, 0, 0, 0);
            if (signer == 0) return false;
            nint first = WTHelperGetProvCertFromChain(signer, 0);
            if (first == 0) return false;
            // CRYPT_PROVIDER_CERT starts with DWORD cbStruct, then an aligned PCCERT_CONTEXT.
            nint leaf = Marshal.ReadIntPtr(first, IntPtr.Size);
            if (leaf == 0) return false;
            bool Matches(string oid)
            {
                var name = new StringBuilder(128);
                return CertGetNameStringW(leaf, 3, 0, oid, name, 128) > 1 && name.ToString() == "Google LLC";
            }
            return Matches("2.5.4.3") && Matches("2.5.4.10");
        }
        finally
        {
            data.Action = 2;
            WinVerifyTrust(-1, ref policy, ref data);
            Marshal.FreeHGlobal(data.File);
            Marshal.FreeCoTaskMem(file.Path);
        }
    }

    public static string Installed(bool chrome)
    {
        string relative = chrome ? @"Google\Chrome\Application\chrome.exe" : @"Antigravity\Antigravity.exe";
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string[] roots = [chrome ? local : Path.Combine(local, "Programs"),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)];
        foreach (string root in roots.Where(Path.IsPathFullyQualified))
        {
            string path = Path.Combine(root, relative);
            if (File.Exists(path) && Google(path)) return path;
        }
        throw new Problem($"未找到带有有效 Google 签名的 {(chrome ? "Chrome" : "Antigravity")}，请检查安装位置和签名。");
    }

    public static bool IsProcess(int id, string executable)
    {
        try
        {
            using var process = Process.GetProcessById(id);
            return executable.Equals(process.MainModule?.FileName, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        { return false; }
    }

    [DllImport("iphlpapi.dll")]
    static extern uint GetExtendedTcpTable(nint table, ref int size, bool sort, int family, int kind, uint reserved);
    [DllImport("kernel32.dll")]
    static extern nint CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(nint handle);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool Process32FirstW(nint snap, ref ProcessEntry entry);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool Process32NextW(nint snap, ref ProcessEntry entry);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct ProcessEntry
    {
        public uint Size, Usage, Pid;
        public nuint Heap;
        public uint Module, Threads, Parent;
        public int Priority;
        public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
    }

    static bool ChildOf(int child, int parent)
    {
        nint snap = CreateToolhelp32Snapshot(2, 0);
        if (snap == -1) return false;
        try
        {
            ProcessEntry entry = new() { Size = (uint)Marshal.SizeOf<ProcessEntry>() };
            if (Process32FirstW(snap, ref entry))
                do { if (entry.Pid == child) return entry.Parent == parent; }
                while (Process32NextW(snap, ref entry));
            return false;
        }
        finally { CloseHandle(snap); }
    }

    static int Listener(int port)
    {
        // AF_INET, TCP_TABLE_OWNER_PID_LISTENER. MIB_TCPROW_OWNER_PID contains six DWORDs.
        int size = 0;
        if (GetExtendedTcpTable(0, ref size, false, 2, 3, 0) != 122 || size is < 4 or > 4194304) return 0;
        var table = Marshal.AllocHGlobal(size);
        try
        {
            if (GetExtendedTcpTable(table, ref size, false, 2, 3, 0) != 0) return 0;
            int count = Marshal.ReadInt32(table);
            if (count > (size - 4) / 24) return 0;
            int owner = 0;
            for (int i = 0; i < count; i++)
            {
                nint row = table + 4 + i * 24;
                if (Marshal.ReadInt32(row, 4) != 0x0100007f ||
                    (ushort)IPAddress.NetworkToHostOrder(Marshal.ReadInt16(row, 8)) != port) continue;
                if (owner != 0) return 0;
                owner = Marshal.ReadInt32(row, 20);
            }
            return owner;
        }
        finally { Marshal.FreeHGlobal(table); }
    }

    public static bool DesktopDocument(string url, string exe, int pid)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.UserInfo != "") return false;
        string resources = Path.Combine(Path.GetDirectoryName(exe)!, "resources");
        if (uri.IsFile && uri.Host == "" && !uri.IsUnc)
            return Path.GetFullPath(uri.LocalPath).StartsWith(resources + "\\", StringComparison.OrdinalIgnoreCase);
        if (uri.Scheme != "https" || uri.Host != "127.0.0.1" || uri.Port <= 0) return false;
        int server = Listener(uri.Port);
        return server > 0 && ChildOf(server, pid) && IsProcess(server, Path.Combine(resources, "bin", "language_server.exe"))
            && server == Listener(uri.Port);
    }
}
