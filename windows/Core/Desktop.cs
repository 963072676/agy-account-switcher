namespace Agy;

public enum Role { Group, Button, Link, Tab, Menu, Text, Heading, Dialog, Password }

public sealed class Node(string label, Role role = Role.Group, params Node[] children)
{
    public string Label { get; } = label.Trim().ToLowerInvariant();
    public Role Role { get; } = role;
    public bool Actionable => Role is Role.Button or Role.Link or Role.Menu or Role.Tab;
    public IEnumerable<Node> All => children.SelectMany(c => c.All).Prepend(this);
    public HashSet<string> Emails => All.SelectMany(n => Account.Emails(n.Label)).ToHashSet();
    public bool Has(params string[] texts) => texts.Contains(Label);
    public bool Contains(params string[] parts) => parts.Any(p => Label.Contains(p, StringComparison.Ordinal));
    public Node[] Buttons(params string[] names) => All.Where(n => n.Actionable && n.Has(names)).ToArray();

    // Evaluate context near the control, not unrelated conversations elsewhere in the document.
    public IEnumerable<Node[]> Scopes(Node target)
    {
        foreach (var child in children)
        {
            if (child == target) break;
            if (!child.All.Contains(target)) continue;
            foreach (var scope in child.Scopes(target)) yield return scope;
            break;
        }
        var members = All.Take(161).ToArray();
        if (members.Length <= 160) yield return members;
    }
}

public enum Step { Inspect, Logout, Confirm, Login, Copy, Verify }
public enum ActionKind { Wait, Click, Copy, Finish, Fail }
public enum LoginIssue { Setup, Ineligible, Verification, Expired, Location }
public sealed record Decision(ActionKind Kind, string Message, Node? Control = null, string? Current = null);

public sealed class SwitchFlow(string? target)
{
    static readonly string[] AccountLabels = ["account", "accounts", "account settings", "google account", "账号", "账户", "帐户", "帳號", "帳戶", "账号设置", "账户设置"];
    static readonly string[] Settings = ["settings", "open settings", "preferences", "设置", "偏好设置", "設定", "偏好設定"];
    static readonly string[] Categories = ["general", "appearance", "models", "privacy", "network", "常规", "通用", "外观", "模型", "隐私", "网络", "一般", "外觀", "隱私", "網路"];
    static readonly string[] Logout = ["sign out", "sign out of google", "log out", "退出登录", "退出账户", "退出账号", "登出", "登出帳戶", "退出登入"];
    static readonly string[] Login = ["sign in", "sign in with google", "sign in to google", "continue with google", "使用 google 登录", "使用 google 登入", "使用 google 继续", "通过 google 继续", "用 google 继续", "继续使用 google", "使用 google 帐号继续", "使用 google 繼續", "透過 google 繼續", "登录", "登入"];
    static readonly string[] Copy = ["copy sign-in link", "copy the sign-in link", "copy sign in link", "复制登录链接", "复制登入链接", "複製登入連結", "copy login link", "copy sign-in url", "复制登录网址"];
    bool openedSettings, openedAccount, confirmed, pressedLogin, copied, recovered;
    string? expected, mismatch;

    public Step Phase { get; private set; }
    public LoginIssue? LastIssue { get; private set; }
    public bool Interactive => Phase is Step.Copy or Step.Verify;
    public void Refresh() => openedSettings = openedAccount = false;
    public void RetryCopy() { if (Phase == Step.Copy) copied = false; }
    public void BrowserOpened()
    {
        if (Phase != Step.Copy || target == null) throw new InvalidOperationException();
        Phase = Step.Verify;
        Refresh();
    }

    static Decision Fail(string message) => new(ActionKind.Fail, message);
    static Decision Wait(string message = "") => new(ActionKind.Wait, message);
    static Decision Press(Node button, string message) => new(ActionKind.Click, message, button);
    static bool IsLoginContext(Node root, Node control) =>
        root.Scopes(control).Any(s => s.Any(n => n.Has(AccountLabels) || n.Contains("antigravity"))
            && !s.Any(n => n.Has("add account", "add another account", "添加账号", "添加账户")));

    public Decision Next(Node root)
    {
        LastIssue = null;
        var outs = root.Buttons(Logout);
        var copies = root.Buttons(Copy).Where(n => IsLoginContext(root, n)).ToArray();
        var ins = root.Buttons(Login).Where(n => IsLoginContext(root, n)).ToArray();
        bool signInPage = ins.Length == 1 || copies.Length == 1;
        if (Phase == Step.Confirm)
        {
            if (!confirmed)
            {
                var buttons = root.All.Where(n => n.Role == Role.Dialog
                    && n.All.Any(c => c.Contains("sign out", "log out", "退出登录", "登出"))
                    && !n.All.Any(c => c.Contains("delete", "remove", "删除", "移除", "刪除")))
                    .SelectMany(d => d.Buttons([.. Logout, "confirm", "yes", "确认", "确定", "是", "確認", "確定"])).Distinct().ToArray();
                if (buttons.Length == 1)
                {
                    confirmed = true;
                    return Press(buttons[0], "正在确认退出…");
                }
            }
            if (outs.Length != 0) return Wait("请检查桌面端是否需要确认退出。");
        }

        if (outs.Length != 0)
        {
            var scope = outs.Length == 1 ? root.Scopes(outs[0]).FirstOrDefault(s =>
                s.Any(n => n.Has(AccountLabels)) && s.Any(n => n.Label.Contains('@'))) : null;
            var emails = scope?.SelectMany(n => Account.Emails(n.Label)).Distinct().ToArray();
            if (emails is not [var email] || ins.Length + copies.Length > 0)
                return Fail("无法确认唯一账号，请在 Antigravity 中打开「设置 → 账号」后重试。");
            if (target == null) return new(ActionKind.Finish, "已核对桌面端邮箱。", Current: email);
            if (email == target.ToLowerInvariant())
                return new(ActionKind.Finish, Phase == Step.Inspect ? "已是目标账号，无需切换。" : "已核对邮箱，切换成功。", Current: email);
            if (Phase == Step.Inspect)
            {
                expected = email;
                Phase = Step.Logout;
                return Wait("正在再次核对退出前的账号…");
            }
            if (Phase == Step.Logout)
            {
                if (email != expected) return Changed();
                Phase = Step.Confirm;
                return Press(outs[0], "正在退出原账号…");
            }
            if (mismatch == email) return new(ActionKind.Fail, "当前邮箱与目标不符，已停止。请检查 Chrome 资料。", Current: email);
            mismatch = email;
            return Wait("正在复核桌面端返回的其他邮箱…");
        }
        if (Phase == Step.Logout) return Changed();
        mismatch = null;
        if (LoginError(root) is { } error)
        {
            LastIssue = error;
            var retry = root.Buttons("切换其他账号继续", "切换其他帐号继续", "切换其他账户继续", "切換其他帳戶繼續", "switch accounts to continue",
                "switch account to continue", "use another account", "continue with different account",
                "continue with a different account", "使用其他账号继续", "使用其他帐号继续", "使用其他账户继续",
                "重新登录", "重新登入", "sign in again");
            if (Phase != Step.Inspect || target == null || retry.Length != 1 ||
                !root.Scopes(retry[0]).Any(s => s.Any(n => Error(n) == error))) return Fail(Describe(error));
            recovered = true;
            Phase = Step.Login;
            return Press(retry[0], "正在从上次登录错误页返回…");
        }
        if (signInPage)
        {
            recovered = false;
            if (ins.Length > 1 || copies.Length > 1) return Fail("发现多个登录入口，请手动核对。");
            if (Phase == Step.Inspect && copies.Length == 0 &&
                !root.Scopes(ins[0]).Any(s => s.Any(n => n.Has("welcome to antigravity!", "welcome to antigravity",
                    "欢迎使用 antigravity", "signed out", "not signed in", "you are signed out", "you are not signed in",
                    "sign in to antigravity", "sign in to google antigravity", "未登录", "尚未登录", "已退出登录", "登录 antigravity"))))
                return Wait("请在桌面端打开登录页或「设置 → 账号」。");
            if (target == null) return new(ActionKind.Finish, "桌面端尚未登录。");
            if (Phase == Step.Verify) return Wait();
            if (Phase is Step.Inspect or Step.Confirm) { Phase = Step.Login; Refresh(); }
            if (copies.Length == 1 && !copied)
            {
                Phase = Step.Copy;
                copied = true;
                return new(ActionKind.Copy, "正在读取本次登录链接…", copies[0]);
            }
            if (Phase == Step.Login && !pressedLogin && ins.Length == 1)
            {
                pressedLogin = true;
                return Press(ins[0], "正在生成 Google 登录请求…");
            }
            return Wait();
        }
        if (Phase is Step.Confirm or Step.Login) return Wait();
        return Navigate(root);
    }

    static Decision Changed() => Fail("桌面端账号或窗口已变化，已停止操作。");

    Decision Navigate(Node root)
    {
        var accounts = root.All.Where(n => n.Actionable &&
            (n.Has(AccountLabels) && root.Scopes(n).Any(s => s.Any(c => c.Has(Settings) || c.Has(Categories))) ||
             n.Role == Role.Button && n.Label.Contains('@') && n.Emails.Count == 1 &&
             !n.Contains("delete", "remove", "sign out", "log out", "删除", "移除", "退出", "登出") &&
             root.Scopes(n).Any(s => s.Where(c => c.Actionable && c.Has(Categories)).Select(c => c.Label).Distinct().Count() >= 2))).ToArray();
        if (accounts.Length > 0)
        {
            if (accounts.Length != 1 || openedAccount) return Wait();
            openedAccount = true;
            return Press(accounts[0], "正在打开账号页…");
        }
        var settings = root.Buttons(Settings).Where(n => root.Scopes(n).Any(s => s.Any(c => c.Has(
            "sidebar", "navigation", "main navigation", "侧边栏", "导航", "側邊欄", "導覽", "new conversation", "new chat",
            "new session", "新建会话", "新建对话", "新建聊天", "新增對話")))).ToArray();
        if (openedSettings || settings.Length != 1) return Wait();
        openedSettings = true;
        return Press(settings[0], "正在打开 Antigravity 设置…");
    }

    LoginIssue? LoginError(Node root)
    {
        if (recovered && Phase == Step.Login) return null;
        // A broad "ineligible" or "setup" heading can precede the specific reason.
        var issues = root.All.Select(Error).OfType<LoginIssue>().ToHashSet();
        foreach (var issue in new[] { LoginIssue.Location, LoginIssue.Verification, LoginIssue.Expired,
            LoginIssue.Ineligible, LoginIssue.Setup })
            if (issues.Contains(issue)) return issue;
        return null;
    }
    static string Describe(LoginIssue issue) => issue switch
    {
        LoginIssue.Location => "Antigravity 提示当前所在地不可用，未完成登录。",
        LoginIssue.Ineligible => "账号暂不符合使用条件。",
        LoginIssue.Verification => "请在桌面端完成账号验证后重新登录。",
        LoginIssue.Expired => "登录请求已过期，请重新发起切换。",
        _ => "账号设置失败，请查看桌面端错误信息。"
    };
    static LoginIssue? Error(Node n)
    {
        if (n.Contains("not currently available in your location", "所在的地区暂不支持", "所在位置暂不可用", "所在地区不可用"))
            return LoginIssue.Location;
        if (n.Contains("ineligible to use antigravity", "not eligible for antigravity", "不符合使用条件")) return LoginIssue.Ineligible;
        if (n.Contains("please verify your account, then sign in again", "further action is required to use antigravity", "请验证您的账号"))
            return LoginIssue.Verification;
        if (n.Contains("context deadline exceeded", "登录超时")) return LoginIssue.Expired;
        if (n.Contains("unexpected issue setting up your account", "设置账号时出现意外")) return LoginIssue.Setup;
        return null;
    }
}
