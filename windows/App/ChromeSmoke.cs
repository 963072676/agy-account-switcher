using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Agy;

// Exercise Chrome's real Windows accessibility provider, never an existing user profile.
// The two synthetic pages are local and cannot submit credentials or open external links.
internal static class ChromeSmoke
{
    public static int Run()
    {
        var root = Directory.CreateTempSubdirectory("agy-test-");
        int status = 20;
        try
        {
            string chrome = Trust.Installed(true);
            string file = Path.Combine(root.FullName, "fixture.html");
            string expected = new Uri(file).AbsoluteUri;
            File.WriteAllText(file, """
                <!DOCTYPE html><meta charset="utf-8"><title>AGY local test</title>
                <h1>Choose an account</h1><p>Google Antigravity</p>
                <button onclick="document.body.innerHTML='<h1>Account</h1><p>test@example.org</p><button>Sign out</button>'">test@example.org</button>
                """);
            var start = new ProcessStartInfo(chrome) { UseShellExecute = false };
            foreach (var arg in new[] { "--user-data-dir=" + Path.Combine(root.FullName, "data"), "--no-first-run",
                "--no-default-browser-check", "--disable-background-networking", "--disable-sync",
                "--force-renderer-accessibility", "--new-window", expected })
                start.ArgumentList.Add(arg);
            status = 21;
            using var process = Process.Start(start)!;
            try
            {
                var client = new Automation();
                string? tab = null;
                var clock = Stopwatch.StartNew();
                while (!process.HasExited && clock.Elapsed.TotalSeconds < 35)
                {
                    Thread.Sleep(400);
                    var handles = Windows.List(chrome).Where(w => Windows.Pid(w) == process.Id).ToArray();
                    if (handles.Length != 1) continue;
                    try
                    {
                        status = Math.Max(status, 22);
                        var page = client.Read(handles[0], url => url == expected && !process.HasExited);
                        status = Math.Max(status, 23);
                        if (page.Tab.Length == 0) continue;
                        if (tab != null)
                        {
                            if (page.Tab != tab) return 26;
                            if (new SwitchFlow(null).Next(page.Root).Current == "test@example.org") return 0;
                            continue;
                        }
                        status = 24;
                        if (GooglePage.Pick(page.Root, "test@example.org") is not { } button) continue;
                        tab = page.Tab;
                        status = 25;
                        page.Click(button, CancellationToken.None);
                    }
                    catch (Exception ex) when (ex is COMException or Problem) { }
                }
            }
            finally
            {
                if (!process.HasExited) { process.CloseMainWindow(); process.WaitForExit(4000); }
            }
        }
        catch (Exception) { return status; }
        finally
        {
            try { root.Delete(true); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
        return status;
    }
}
