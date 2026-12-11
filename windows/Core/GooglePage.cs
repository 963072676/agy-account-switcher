namespace Agy;

public static class GooglePage
{
    public static bool Human(Node n) => n.Role == Role.Password || n.Contains("2-step", "two-step", "2 step", "verify it’s you", "verify it's you",
        "verify your identity", "captcha", "robot", "password", "passkey", "security key", "verification code",
        "验证码", "密碼", "密码", "通行密钥", "通行金鑰", "安全密钥", "安全金鑰", "两步验证", "兩步驗證",
        "验证您的身份", "驗證您的身分", "确认您的身份", "確認您的身分", "验证身份", "機器人", "机器人");
    static bool App(Node n) => n.Has("antigravity", "google antigravity", "continue to antigravity", "sign in to antigravity",
        "continue to google antigravity", "sign in to google antigravity", "to continue to google antigravity",
        "choose an account to continue to google antigravity", "继续前往 google antigravity", "继续使用 google antigravity",
        "繼續前往 google antigravity", "繼續使用 google antigravity", "继续前往 antigravity", "登录 google antigravity",
        "选择账号继续前往 google antigravity", "选择帐号继续前往 google antigravity");
    public static bool Chooser(Node n) => n.Has("choose an account", "select an account", "选择账号", "选择帐号",
        "选择账户", "選擇帳戶", "選擇帳號", "choose an account to continue to google antigravity", "选择账号继续前往 google antigravity");

    public static Node? Pick(Node root, string email)
    {
        if (root.All.Any(Human) || !root.All.Any(App) || !root.All.Any(Chooser)) return null;
        var matches = root.All.Where(n => n.Actionable && n.Emails.SetEquals([email.ToLowerInvariant()])).ToArray();
        return matches.Length == 1 ? matches[0] : null;
    }

    public static Node? Consent(Node root, string email, bool native)
    {
        if (!root.All.Any(App) || root.All.Any(Human) || !root.Emails.SetEquals([email.ToLowerInvariant()])
            || root.All.Any(n => n.Contains("agree", "accept the terms", "同意", "接受服务条款"))) return null;
        if (native)
        {
            var headings = root.All.Where(n => n.Role == Role.Heading).ToArray();
            if (headings.Length != 1 || !headings[0].Has("确定您是从 google 下载了此应用",
                "make sure you downloaded this app from google", "確認您是從 google 下載這個應用程式")
                || !root.All.Any(n => n.Label == "google antigravity")
                || root.All.Any(n => n.Contains("allow", "允许", "允許", "permission", "access to", "访问权限", "存取權"))) return null;
        }
        var buttons = native ? root.Buttons("登录", "登入", "sign in") : root.Buttons("continue", "继续", "繼續", "allow", "允许", "允許");
        return buttons is [{ Role: Role.Button } button] ? button : null;
    }
}

public sealed class BrowserFlow(AuthLink request, string email, bool confirmDownload)
{
    string? selectedTab;
    long chosenAt;
    bool finished;
    readonly HashSet<string> continued = [];

    public void Interrupt() => finished = true;
    public bool Relevant(string url) => !finished && (request.Matches(url) || (selectedTab != null && request.NativePage(url)));

    public Decision Next(string url, string tab, Node root, long now)
    {
        static Decision Manual() => new(ActionKind.Wait, "请在新打开的 Chrome 窗口核对邮箱，完成授权或身份验证。");
        if (finished || root.All.Any(GooglePage.Human) || tab.Length == 0 || (selectedTab != null && selectedTab != tab)) { Interrupt(); return Manual(); }
        if (request.NativePage(url))
        {
            Interrupt();
            if (!confirmDownload || selectedTab == null || now - chosenAt is < 0 or > 30000 ||
                GooglePage.Consent(root, email, true) is not { } login) return Manual();
            return new(ActionKind.Click, "已核对签名、会话和邮箱，正在确认应用来源…", login);
        }
        if (!request.Matches(url)) { Interrupt(); return Manual(); }
        if (root.All.Any(GooglePage.Chooser))
        {
            if (selectedTab != null || GooglePage.Pick(root, email) is not { } account) return Manual();
            selectedTab = tab;
            chosenAt = now;
            return new(ActionKind.Click, "已选择目标账号，正在等待 Google 返回…", account);
        }
        if (request.RoutineConsent && continued.Count < 2 && GooglePage.Consent(root, email, false) is { } next && continued.Add(url))
            return new(ActionKind.Click, "正在继续 Google 登录…", next);
        return Manual();
    }
}
