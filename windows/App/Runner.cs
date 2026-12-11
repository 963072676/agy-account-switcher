using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Agy;

internal sealed record Update(string Text, Step Phase, bool Done = false, bool Ok = false, string? Current = null);

internal sealed class Runner(Control ui, Profiles profiles, Account? target, bool confirmDownload, IProgress<Update> progress)
{
    readonly SwitchFlow flow = new(target?.Email);
    int refresh, recopy;
    public void Refresh() => Interlocked.Exchange(ref refresh, 1);
    public void Recopy() => Interlocked.Exchange(ref recopy, 1);
    void Report(string text) => progress.Report(new(text, flow.Phase));

    public static void Launch(string exe, params string[] arguments)
    {
        if (!Trust.Google(exe)) throw new Problem("无法验证应用的 Google 签名。");
        var start = new ProcessStartInfo(exe) { UseShellExecute = false };
        foreach (string argument in arguments) start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new Problem("无法启动应用，请检查安装位置。");
    }

    public void OpenProfile()
    {
        if (target == null || !profiles.Exists(target.ChromeProfileDirectory)) throw new Problem("Chrome 资料不可用。");
        Launch(Trust.Installed(true), "--new-window", "--profile-directory=" + target.ChromeProfileDirectory, "chrome://newtab/");
    }

    public Update Run(CancellationToken token)
    {
        string exe = Trust.Installed(false);
        string? chrome = null;
        if (target != null)
        {
            target.Validate();
            if (!profiles.Exists(target.ChromeProfileDirectory))
                throw new Problem("目标 Chrome 资料不存在，请先在「管理账号」中修改。");
            chrome = Trust.Installed(true);
        }
        token.ThrowIfCancellationRequested();
        if (Windows.List(exe).Count == 0)
        {
            Report("正在启动 Antigravity…");
            Launch(exe, "--force-renderer-accessibility");
        }

        var automation = new Automation();
        var clock = Stopwatch.StartNew();
        long last = 0;
        int pid = 0;
        nint desktop = 0;
        string? problem = null;
        Browser? browser = null;
        uint? manualCopy = null;
        while (clock.Elapsed.TotalMinutes < 10)
        {
            token.ThrowIfCancellationRequested();
            if (Interlocked.Exchange(ref refresh, 0) != 0) { flow.Refresh(); last = clock.ElapsedMilliseconds; }
            if (Interlocked.Exchange(ref recopy, 0) != 0) flow.RetryCopy();
            var windows = Windows.List(exe);
            if (windows.Count > 1) throw new Problem("检测到多个 Antigravity 窗口，请只保留一个主窗口后重试。");
            Snapshot? snapshot = null;
            if (windows.Count == 1)
            {
                nint hwnd = windows.Single();
                int owner = Windows.Pid(hwnd);
                if (pid != 0 && (pid != owner || desktop != hwnd && flow.Phase == Step.Logout))
                    throw new Problem("Antigravity 实例或窗口已变更，请重新检测。");
                desktop = hwnd;
                pid = owner;
                try
                {
                    snapshot = automation.Read(hwnd, url => Trust.IsProcess(owner, exe) && Trust.DesktopDocument(url, exe, owner));
                    problem = null;
                }
                catch (Problem ex) { problem = ex.Message; }
                catch (COMException) { problem = "无法读取窗口，请确保两个应用均以普通用户权限运行。"; }
            }
            else problem = "未找到可见的 Antigravity 窗口，请恢复主窗口后重试。";
            token.ThrowIfCancellationRequested();
            if (snapshot != null)
            {
                var previous = flow.Phase;
                var action = flow.Next(snapshot.Root);
                if (action.Kind is ActionKind.Finish or ActionKind.Fail)
                    return new(action.Message, flow.Phase, true, action.Kind == ActionKind.Finish, action.Current);
                if (previous != flow.Phase || action.Kind != ActionKind.Wait) last = clock.ElapsedMilliseconds;
                if (action.Message != "") Report(action.Message);
                if (action.Kind == ActionKind.Click)
                {
                    if (flow.Phase == Step.Confirm && (!Trust.Google(exe) || chrome == null || !Trust.Google(chrome) ||
                        !profiles.Exists(target!.ChromeProfileDirectory))) throw new Problem("应用或资料已更改，已停止退出。");
                    snapshot.Click(action.Control!, token);
                }
                AuthLink? link = null;
                if (action.Kind == ActionKind.Copy)
                {
                    link = Copy(snapshot, action.Control!, pid, token);
                    manualCopy = Windows.GetClipboardSequenceNumber();
                    if (link == null)
                        Report("未取得有效链接。请在 Antigravity 中点「复制登录链接」，或清空非文本剪贴板后点「重新复制」。");
                }
                else if (flow.Phase == Step.Copy && manualCopy is uint before && before != Windows.GetClipboardSequenceNumber())
                {
                    manualCopy = Windows.GetClipboardSequenceNumber();
                    if (Windows.GetForegroundWindow() == desktop && Windows.Pid(Windows.GetClipboardOwner()) == pid &&
                        snapshot.Root.Buttons("copy sign-in link", "copy the sign-in link", "复制登录链接", "複製登入連結", "copy login link").Length == 1)
                        link = OnUi(() => ReadLink(manualCopy.Value, pid));
                }
                if (link != null && target != null && chrome != null)
                {
                    if (!profiles.Exists(target.ChromeProfileDirectory)) throw new Problem("目标 Chrome 资料已变化，请检查后重试。");
                    browser = new Browser(chrome, exe, pid, link, target.Email, confirmDownload);
                    token.ThrowIfCancellationRequested();
                    Launch(chrome, "--new-window", "--profile-directory=" + target.ChromeProfileDirectory, link.Url);
                    flow.BrowserOpened();
                    Report("请在新打开的 Chrome 窗口完成登录，正在等待桌面端返回…");
                }
            }
            if (!flow.Interactive && clock.ElapsedMilliseconds - last > 26000)
                throw new Problem(problem ?? (flow.Phase == Step.Inspect ? "未识别当前账号。请打开「设置 → 账号」后重新检测。"
                    : "本步等待超时，请检查桌面端的退出确认或登录提示。"));
            if (browser != null && Windows.GetForegroundWindow() != desktop)
            {
                string? status = browser.Tick(automation, token);
                if (status != null) Report(status);
            }
            else if (problem != null) Report(problem);
            if (token.WaitHandle.WaitOne(flow.Interactive ? 1050 : 500)) token.ThrowIfCancellationRequested();
        }
        throw new Problem("登录等待超时。手动完成后可以点「检测当前账号」，无需重复退出。");
    }

    T OnUi<T>(Func<T> fn) => (T)ui.Invoke(fn)!;

    static AuthLink? ReadLink(uint sequence, int pid)
    {
        if (Windows.Pid(Windows.GetClipboardOwner()) != pid || sequence == 0) return null;
        var value = Clipboard.GetText();
        return sequence == Windows.GetClipboardSequenceNumber() ? AuthLink.Parse(value) : null;
    }

    AuthLink? Copy(Snapshot snapshot, Node button, int pid, CancellationToken token)
    {
        // Leave rich formats, files and images untouched. An unrelated clipboard update wins.
        uint before = Windows.GetClipboardSequenceNumber();
        try
        {
            var saved = OnUi(() =>
            {
                var data = Clipboard.GetDataObject();
                if (data == null) return "";
                if (data.GetFormats(false).Any(f => f is not ("UnicodeText" or "Text" or "OEMText" or "Locale" or "System.String")))
                    return null;
                var text = Clipboard.GetText();
                return text.Length < 1024 * 1024 ? text : null;
            });
            if (saved == null || before == 0 || before != Windows.GetClipboardSequenceNumber()) return null;
            snapshot.Click(button, token);
            for (int i = 0; i < 35; i++)
            {
                if (token.WaitHandle.WaitOne(100)) token.ThrowIfCancellationRequested();
                uint copied = Windows.GetClipboardSequenceNumber();
                if (copied == before) continue;
                return OnUi(() =>
                {
                    var link = ReadLink(copied, pid);
                    if (link != null && Windows.GetClipboardSequenceNumber() == copied)
                    {
                        if (saved == "") Clipboard.Clear(); else Clipboard.SetText(saved);
                    }
                    return link;
                });
            }
        }
        catch (Exception ex) when (ex is ExternalException or System.Reflection.TargetInvocationException or Problem) { }
        return null;
    }
}

internal sealed class Browser(string chrome, string exe, int desktopPid, AuthLink request, string email, bool confirm)
{
    readonly HashSet<nint> old = Windows.List(chrome, true);
    readonly BrowserFlow flow = new(request, email, confirm);
    nint selected;
    int pid;
    bool stopped;

    public string? Tick(Automation automation, CancellationToken token)
    {
        if (stopped) return null;
        try
        {
            var matches = Windows.List(chrome).Except(old).ToArray();
            if (matches.Length == 0 && selected == 0) return null;
            if (matches.Length != 1 || selected != 0 && matches[0] != selected) return Manual();
            var window = matches[0];
            if (Windows.GetForegroundWindow() != window) return null;
            int owner = Windows.Pid(window);
            if (selected != 0 && owner != pid) return Manual();
            bool Trusted(string url) => Windows.GetForegroundWindow() == window && Trust.IsProcess(owner, chrome) &&
                Trust.IsProcess(desktopPid, exe) && (request.Matches(url) || request.NativePage(url));
            var page = automation.Read(window, Trusted);
            selected = window;
            pid = owner;
            string tab = page.Tab;
            if (!flow.Relevant(page.Url) || tab.Length == 0) return Manual();
            if (request.NativePage(page.Url) && (!Trust.Google(exe) || !Trust.Google(chrome))) return Manual();
            var next = flow.Next(page.Url, tab, page.Root, Environment.TickCount64);
            if (next.Kind == ActionKind.Click)
            {
                if (page.Tab != tab || !Trusted(page.Url)) return Manual();
                page.Click(next.Control!, token);
            }
            return next.Message;
        }
        catch (Exception ex) when (ex is COMException or Problem)
        {
            return selected == 0 ? null : Manual();
        }
    }

    string Manual()
    {
        stopped = true;
        flow.Interrupt();
        return "请在目标 Chrome 窗口核对账号并手动完成登录，工具会继续核对桌面端。";
    }
}
