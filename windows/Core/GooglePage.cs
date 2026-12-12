namespace Agy;

public enum BrowserCheck
{
    None, Interrupted, HumanVerification, MissingTab, TabChanged, UnboundRequest, NotRecognized,
    MissingApp, MissingChooser, NoTargetControl, MultipleTargetControls, AlreadySelected,
    SourceConfirmationOff, MissingSelection, SelectionExpired, EmailMissing, EmailMismatch, MultipleEmails,
    Terms, HeadingCount, HeadingText, AppName, AdditionalPermissions, ButtonCount, ButtonRole, DuplicateConsent,
    ChooseAccount, Continue, ConfirmSource
}

// These fields are counts and flags only. No page string, account, or request field belongs in a trace.
public readonly record struct PageFacts(int Nodes, int Headings, int SourceHeadings, int SourceLabels,
    bool App, bool ExactApp, bool Chooser, bool Human, bool Terms, bool Permissions,
    int Emails, bool Target, int TargetControls, int LoginButtons, int ContinueButtons);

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
    static bool SourceLabel(Node n) => n.Has("确定您是从 google 下载了此应用",
        "make sure you downloaded this app from google", "確認您是從 google 下載這個應用程式");
    static bool Terms(Node n) => n.Contains("agree", "accept the terms", "同意", "接受服务条款");
    static bool Permissions(Node n) => n.Contains("allow", "允许", "允許", "permission", "access to", "访问权限", "存取權");
    static Node[] TargetControls(Node root, string email) =>
        root.All.Where(n => n.Actionable && n.Emails.SetEquals([email.ToLowerInvariant()])).ToArray();
    static Node[] Buttons(Node root, bool native) => native ? root.Buttons("登录", "登入", "sign in")
        : root.Buttons("continue", "继续", "繼續", "allow", "允许", "允許");

    public static PageFacts Inspect(Node root, string email)
    {
        var nodes = root.All.ToArray();
        var headings = nodes.Where(n => n.Role == Role.Heading).ToArray();
        var emails = root.Emails;
        return new(nodes.Length, headings.Length, headings.Count(SourceLabel), nodes.Count(SourceLabel),
            nodes.Any(App), nodes.Any(n => n.Label == "google antigravity"), nodes.Any(Chooser),
            nodes.Any(Human), nodes.Any(Terms), nodes.Any(Permissions), emails.Count, emails.Contains(email.ToLowerInvariant()),
            TargetControls(root, email).Length, Buttons(root, true).Length, Buttons(root, false).Length);
    }

    public static Node? Pick(Node root, string email) => Pick(root, email, out _);
    public static Node? Pick(Node root, string email, out BrowserCheck reason)
    {
        if (root.All.Any(Human)) { reason = BrowserCheck.HumanVerification; return null; }
        if (!root.All.Any(App)) { reason = BrowserCheck.MissingApp; return null; }
        if (!root.All.Any(Chooser)) { reason = BrowserCheck.MissingChooser; return null; }
        var matches = TargetControls(root, email);
        reason = matches.Length switch { 0 => BrowserCheck.NoTargetControl, 1 => BrowserCheck.ChooseAccount,
            _ => BrowserCheck.MultipleTargetControls };
        return matches.Length == 1 ? matches[0] : null;
    }

    public static Node? Consent(Node root, string email, bool native) => Consent(root, email, native, out _);
    public static Node? Consent(Node root, string email, bool native, out BrowserCheck reason)
    {
        var page = Inspect(root, email);
        reason = page.Human ? BrowserCheck.HumanVerification : !page.App ? BrowserCheck.MissingApp :
            page.Emails == 0 ? BrowserCheck.EmailMissing : page.Emails > 1 ? BrowserCheck.MultipleEmails :
            !page.Target ? BrowserCheck.EmailMismatch : page.Terms ? BrowserCheck.Terms :
            native && page.Headings != 1 ? BrowserCheck.HeadingCount :
            native && page.SourceHeadings != 1 ? BrowserCheck.HeadingText :
            native && !page.ExactApp ? BrowserCheck.AppName :
            native && page.Permissions ? BrowserCheck.AdditionalPermissions : BrowserCheck.None;
        if (reason != BrowserCheck.None) return null;
        var buttons = Buttons(root, native);
        if (buttons.Length != 1) { reason = BrowserCheck.ButtonCount; return null; }
        if (buttons[0].Role != Role.Button) { reason = BrowserCheck.ButtonRole; return null; }
        reason = native ? BrowserCheck.ConfirmSource : BrowserCheck.Continue;
        return buttons[0];
    }
}

public sealed class BrowserFlow(AuthLink request, string email, bool confirmDownload)
{
    string? selectedTab;
    long chosenAt;
    bool finished;
    readonly HashSet<string> continued = [];

    public BrowserCheck LastCheck { get; private set; }
    public bool Selected => selectedTab != null;
    public bool Finished => finished;
    public bool CanWaitForDocument(string tab, long now) => !finished && selectedTab != null &&
        selectedTab == tab && now - chosenAt is >= 0 and <= 5000;
    public void Interrupt() => finished = true;
    public bool Relevant(string url) => !finished && (request.Matches(url) || (selectedTab != null && request.NativePage(url)));

    public Decision Next(string url, string tab, Node root, long now)
    {
        Decision Manual(BrowserCheck reason, bool stop = false)
        {
            LastCheck = reason;
            if (stop) Interrupt();
            return new(ActionKind.Wait, $"请在新打开的 Chrome 窗口核对邮箱，完成授权或身份验证。（{reason}）");
        }
        if (finished) return Manual(BrowserCheck.Interrupted);
        if (root.All.Any(GooglePage.Human)) return Manual(BrowserCheck.HumanVerification, true);
        if (tab.Length == 0) return Manual(BrowserCheck.MissingTab, true);
        if (selectedTab != null && selectedTab != tab) return Manual(BrowserCheck.TabChanged, true);
        if (request.NativePage(url))
        {
            Interrupt();
            if (!confirmDownload) return Manual(BrowserCheck.SourceConfirmationOff);
            if (selectedTab == null) return Manual(BrowserCheck.MissingSelection);
            if (now - chosenAt is < 0 or > 30000) return Manual(BrowserCheck.SelectionExpired);
            if (GooglePage.Consent(root, email, true, out var reason) is not { } login) return Manual(reason);
            LastCheck = BrowserCheck.ConfirmSource;
            return new(ActionKind.Click, "已核对签名、会话和邮箱，正在确认应用来源…", login);
        }
        if (!request.Matches(url)) return Manual(BrowserCheck.UnboundRequest, true);
        if (root.All.Any(GooglePage.Chooser))
        {
            if (selectedTab != null)
            {
                LastCheck = BrowserCheck.AlreadySelected;
                return new(ActionKind.Wait, "已选择目标账号，正在等待 Google 跳转…");
            }
            if (GooglePage.Pick(root, email, out var reason) is not { } account) return Manual(reason);
            selectedTab = tab;
            chosenAt = now;
            LastCheck = BrowserCheck.ChooseAccount;
            return new(ActionKind.Click, "已选择目标账号，正在等待 Google 返回…", account);
        }
        if (!request.RoutineConsent) return Manual(BrowserCheck.NotRecognized);
        if (continued.Count >= 2 || continued.Contains(url)) return Manual(BrowserCheck.DuplicateConsent);
        if (GooglePage.Consent(root, email, false, out var other) is not { } next) return Manual(other);
        continued.Add(url);
        LastCheck = BrowserCheck.Continue;
        return new(ActionKind.Click, "正在继续 Google 登录…", next);
    }
}
