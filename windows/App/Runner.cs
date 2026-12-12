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
        using var log = new SwitchLog(target != null);
        log.Write(new(SwitchEvent.Start, AutoConfirm: confirmDownload));
        try
        {
            var result = RunCore(token, log);
            log.Write(new(SwitchEvent.Complete, flow.Phase, Success: result.Ok, Issue: flow.LastIssue,
                TargetMatched: result.Current != null && result.Current.Equals(target?.Email, StringComparison.OrdinalIgnoreCase)));
            return result;
        }
        catch (OperationCanceledException) { log.Write(new(SwitchEvent.Cancelled, flow.Phase)); throw; }
        catch (Exception ex) { log.Write(new(SwitchEvent.Failed, flow.Phase, ErrorCode: ex.HResult)); throw; }
    }

    Update RunCore(CancellationToken token, SwitchLog log)
    {
        string exe = Trust.Installed(false);
        log.Write(new(SwitchEvent.DesktopTrusted));
        string? chrome = null;
        if (target != null)
        {
            target.Validate();
            if (!profiles.Exists(target.ChromeProfileDirectory))
                throw new Problem("目标 Chrome 资料不存在，请先在「管理账号」中修改。");
            chrome = Trust.Installed(true);
            log.Write(new(SwitchEvent.ChromeTrusted));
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
                catch (Problem ex) { problem = ex.Message; log.Write(new(SwitchEvent.DesktopReadFailed, flow.Phase, ErrorCode: ex.HResult)); }
                catch (COMException ex) { problem = "无法读取窗口，请确保两个应用均以普通用户权限运行。"; log.Write(new(SwitchEvent.DesktopReadFailed, flow.Phase, ErrorCode: ex.HResult)); }
            }
            else problem = "未找到可见的 Antigravity 窗口，请恢复主窗口后重试。";
            token.ThrowIfCancellationRequested();
            if (snapshot != null)
            {
                var previous = flow.Phase;
                var action = flow.Next(snapshot.Root);
                log.Write(new(SwitchEvent.DesktopAction, flow.Phase, action.Kind, Issue: flow.LastIssue));
                if (action.Kind is ActionKind.Finish or ActionKind.Fail)
                {
                    string prefix = browser?.SourceConfirmed == true && action.Kind == ActionKind.Fail
                        ? "已自动点击 Google 来源确认。" : "";
                    return new(prefix + action.Message, flow.Phase, true, action.Kind == ActionKind.Finish, action.Current);
                }
                if (previous != flow.Phase || action.Kind != ActionKind.Wait) last = clock.ElapsedMilliseconds;
                if (action.Message != "") Report(action.Message);
                if (action.Kind == ActionKind.Click)
                {
                    if (flow.Phase == Step.Confirm && (!Trust.Google(exe) || chrome == null || !Trust.Google(chrome) ||
                        !profiles.Exists(target!.ChromeProfileDirectory))) throw new Problem("应用或资料已更改，已停止退出。");
                    if (previous == Step.Logout && flow.Phase == Step.Confirm)
                    {
                        // Fail before signing out when the current clipboard cannot
                        // be preserved. Take a fresh snapshot at the actual copy.
                        using var saved = OnUi(() => ClipboardBackup.Capture(ui.Handle, Windows.GetClipboardSequenceNumber()));
                        log.Write(new(SwitchEvent.ClipboardPreflight, flow.Phase, Success: saved != null));
                        if (saved == null)
                            throw new Problem("暂时无法保留剪贴板，原账号未退出。请稍后重试，或复制一段普通文字后再切换。");
                    }
                    snapshot.Click(action.Control!, token);
                    log.Write(new(SwitchEvent.DesktopInvoked, flow.Phase));
                }
                AuthLink? link = null;
                if (action.Kind == ActionKind.Copy)
                {
                    link = Copy(snapshot, action.Control!, pid, token, out string problemCopy);
                    log.Write(new(SwitchEvent.Clipboard, flow.Phase, Success: link != null));
                    manualCopy = Windows.GetClipboardSequenceNumber();
                    if (link == null) Report(problemCopy);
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
                    log.Write(new(SwitchEvent.Request, Native: link.RequestCheck, Bound: link.HasBinding));
                    browser = new Browser(chrome, exe, pid, link, target.Email, confirmDownload, log);
                    token.ThrowIfCancellationRequested();
                    Launch(chrome, "--new-window", "--profile-directory=" + target.ChromeProfileDirectory, link.Url);
                    flow.BrowserOpened();
                    log.Write(new(SwitchEvent.BrowserLaunched, flow.Phase));
                    Report($"已请求用 Chrome {target.ChromeProfileDirectory} 打开登录页，请在新窗口完成登录。");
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
        log.Write(new(SwitchEvent.Timeout, flow.Phase));
        throw new Problem("登录等待超时。手动完成后可以点「检测当前账号」，无需重复退出。");
    }

    T OnUi<T>(Func<T> fn) => (T)ui.Invoke(fn)!;

    static AuthLink? ReadLink(uint sequence, int pid)
    {
        if (Windows.Pid(Windows.GetClipboardOwner()) != pid || sequence == 0) return null;
        var value = Clipboard.GetText();
        return sequence == Windows.GetClipboardSequenceNumber() ? AuthLink.Parse(value) : null;
    }

    AuthLink? Copy(Snapshot snapshot, Node button, int pid, CancellationToken token, out string detail)
    {
        detail = "剪贴板忙或格式无法安全保留，尚未打开 Chrome。请在桌面端点「复制登录链接」，或复制一段普通文字后点「重新复制」。";
        uint before = Windows.GetClipboardSequenceNumber();
        try
        {
            using var saved = OnUi(() => ClipboardBackup.Capture(ui.Handle, before));
            if (saved == null || before != Windows.GetClipboardSequenceNumber()) return null;
            detail = "未检测到 Antigravity 写入登录链接。请在桌面端点「复制登录链接」，或点「重新复制」。";
            snapshot.Click(button, token);
            for (int i = 0; i < 35; i++)
            {
                // Finish restoring the clipboard after a click even if cancellation
                // has been requested. Run checks cancellation again before launch.
                Thread.Sleep(100);
                uint copied = Windows.GetClipboardSequenceNumber();
                if (copied == before) continue;
                detail = "剪贴板来源已变化或登录链接无效，未打开 Chrome。请重新生成登录请求后重试。";
                return OnUi(() =>
                {
                    var link = ReadLink(copied, pid);
                    if (link != null) saved.Restore(copied, pid);
                    return link;
                });
            }
        }
        catch (Exception ex) when (ex is ExternalException or System.Reflection.TargetInvocationException or Problem) { }
        return null;
    }
}

internal sealed class Browser(string chrome, string exe, int desktopPid, AuthLink request, string email, bool confirm, SwitchLog log)
{
    readonly HashSet<nint> old = Windows.List(chrome, true);
    readonly BrowserFlow flow = new(request, email, confirm);
    public bool SourceConfirmed { get; private set; }
    nint selected;
    int pid;

    public string? Tick(Automation automation, CancellationToken token)
    {
        if (flow.Finished) return null;
        bool invoking = false;
        bool onlyAuxiliary = true;
        try
        {
            var matches = Windows.List(chrome).Except(old).ToArray();
            if (matches.Length == 0 && selected == 0) { log.Write(new(SwitchEvent.NoWindow)); return null; }
            if (matches.Length != 1) return Manual(SwitchEvent.MultipleWindows, matches.Length);
            if (selected != 0 && matches[0] != selected) return Manual(SwitchEvent.WindowChanged);
            var window = matches[0];
            if (Windows.GetForegroundWindow() != window) { log.Write(new(SwitchEvent.WaitingForeground)); return null; }
            int owner = Windows.Pid(window);
            if (selected != 0 && owner != pid) return Manual(SwitchEvent.OwnerChanged);
            bool Trusted(string url)
            {
                bool foreground = Windows.GetForegroundWindow() == window;
                var doc = AuthLink.Classify(url);
                if (doc is not (DocumentKind.Empty or DocumentKind.Auxiliary)) onlyAuxiliary = false;
                if (!foreground || !Trust.IsProcess(owner, chrome) || !Trust.IsProcess(desktopPid, exe))
                {
                    log.Write(new(SwitchEvent.InspectDocument, Document: doc, Foreground: foreground, Success: false));
                    return false;
                }
                var native = request.CheckNativePage(url);
                bool bound = request.Matches(url);
                log.Write(new(SwitchEvent.InspectDocument, Native: native, Bound: bound, Selected: flow.Selected, Document: doc));
                return bound || native == NativeCheck.Ok;
            }
            var page = automation.Read(window, Trusted);
            selected = window;
            pid = owner;
            string tab = page.Tab;
            var native = request.CheckNativePage(page.Url);
            log.Write(new(SwitchEvent.BrowserPage, Native: native, Bound: request.Matches(page.Url),
                Selected: flow.Selected, Tabs: page.TabCount, Page: GooglePage.Inspect(page.Root, email)));
            if (!flow.Relevant(page.Url)) return Manual(SwitchEvent.NotBound);
            if (tab.Length == 0) return Manual(SwitchEvent.InvalidTabs);
            if (native == NativeCheck.Ok)
            {
                if (!Trust.Google(exe) || !Trust.Google(chrome)) return Manual(SwitchEvent.SignatureRejected);
                log.Write(new(SwitchEvent.SignatureVerified));
            }
            var next = flow.Next(page.Url, tab, page.Root, Environment.TickCount64);
            log.Write(new(SwitchEvent.Decision, Action: next.Kind, Check: flow.LastCheck, Stopped: flow.Finished));
            if (next.Kind == ActionKind.Click)
            {
                if (page.Tab != tab || !Trusted(page.Url)) return Manual(SwitchEvent.RecheckFailed);
                invoking = true;
                page.Click(next.Control!, token);
                log.Write(new(SwitchEvent.Invoked, Check: flow.LastCheck));
                if (flow.LastCheck == BrowserCheck.ConfirmSource)
                {
                    SourceConfirmed = true;
                    return "已自动点击 Google 来源确认，正在核对 Antigravity 账号…";
                }
            }
            return next.Message;
        }
        catch (Exception ex) when (ex is COMException or Problem)
        {
            var stage = invoking ? SwitchEvent.InvokeFailed : SwitchEvent.BrowserReadFailed;
            var read = ex as Problem;
            log.Write(new(stage, Check: flow.LastCheck, ErrorCode: ex.HResult, Failure: read?.Failure ?? ReadFailure.Com,
                Documents: read?.Documents, Matches: read?.Matches));
            // Chromium can detach the chooser before attaching its next document.
            // Never carry an action across that gap. Only wait on the same tab.
            if (!invoking && onlyAuxiliary && read is { Failure: ReadFailure.NoDocument or ReadFailure.AddressPending or ReadFailure.NoBinding, Tab: { } tab } &&
                flow.CanWaitForDocument(tab, Environment.TickCount64)) return null;
            return selected == 0 ? null : Manual(stage);
        }
    }

    string Manual(SwitchEvent reason, int? count = null)
    {
        flow.Interrupt();
        log.Write(new(reason, Selected: flow.Selected, Stopped: true, Windows: count));
        return $"请在目标 Chrome 窗口核对账号并手动完成登录，工具会继续核对桌面端。（{reason}）";
    }
}
