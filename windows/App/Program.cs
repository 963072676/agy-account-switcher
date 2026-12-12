namespace Agy;

internal static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args is ["--smoke-test"]) return Smoke.Run();
        if (args is ["--smoke-test-chrome"]) return Task.Run(ChromeSmoke.Run).GetAwaiter().GetResult();
        using var mutex = new Mutex(true, @"Local\AgyAccountSwitcher.Win", out bool first);
        if (!first)
        {
            MessageBox.Show("AGY 账号切换已在运行，请从任务栏通知区域打开。", "AGY 账号切换");
            return 0;
        }
        using var form = new MainForm();
        Application.Run(form);
        return 0;
    }
}

internal static class Smoke
{
    // Exercise WinForms, the bundled UIA client and a real button on a private test window.
    public static int Run()
    {
        using (var main = new MainForm(test: true))
        {
            main.Shown += (_, _) => main.BeginInvoke(main.Close);
            Application.Run(main);
        }
        using var fixture = new Form { Text = "AGY test", ClientSize = new Size(420, 160) };
        var button = new Button { Text = "Probe", Dock = DockStyle.Fill };
        fixture.Controls.Add(button);
        int status = 10;
        button.Click += (_, _) => status = 0;
        fixture.Shown += async (_, _) =>
        {
            var hwnd = fixture.Handle;
            try
            {
                await Task.Run(() =>
                {
                    var view = new Automation().Read(hwnd, _ => false, fixture: true);
                    var probe = view.Root.Buttons("probe").Single();
                    view.Click(probe, CancellationToken.None);
                });
                await Task.Delay(400);
            }
            catch (Exception) { status = 11; }
            finally { fixture.Close(); }
        };
        Application.Run(fixture);
        return status;
    }
}

internal sealed class MainForm : Form
{
    static readonly string Home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AgyAccountSwitcher");
    static readonly string ConsentPath = Path.Combine(Home, "confirm-google-download");
    readonly AccountStore store = new(Path.Combine(Home, "accounts.json"));
    readonly Profiles profiles = new(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Google\Chrome\User Data"));
    readonly NotifyIcon tray;
    readonly ContextMenuStrip menu = new();
    readonly Label current = new() { Text = "尚未检测", AutoSize = true, ForeColor = Color.FromArgb(34, 82, 144) };
    readonly Label status = new() { Dock = DockStyle.Fill, AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft };
    readonly ProgressBar progress = new() { Dock = DockStyle.Fill, Maximum = 4 };
    readonly CheckBox confirm = new() { Text = "自动确认 Google 应用来源", AutoSize = true, Margin = new Padding(5, 10, 5, 3) };
    readonly ListView list = new()
    {
        Dock = DockStyle.Fill,
        View = View.Details,
        MultiSelect = false,
        FullRowSelect = true,
        HideSelection = false,
        HeaderStyle = ColumnHeaderStyle.Nonclickable
    };
    readonly Button add, edit, remove, open, check, start, cancel, recopy, refresh;
    readonly bool test;
    Runner? runner;
    CancellationTokenSource? operation;
    Account? Selected => list.SelectedItems.Count == 1 ? list.SelectedItems[0].Tag as Account : null;
    bool exiting;

    internal static Button Make(string text, Action action, bool primary = false)
    {
        var button = new Button
        {
            Text = text,
            AutoSize = true,
            Padding = new Padding(9, 4, 9, 4),
            FlatStyle = FlatStyle.Flat,
            BackColor = primary ? Color.FromArgb(24, 91, 184) : Color.White,
            ForeColor = primary ? Color.White : Color.FromArgb(24, 44, 72),
            Cursor = Cursors.Hand
        };
        button.FlatAppearance.BorderColor = primary ? button.BackColor : Color.FromArgb(211, 220, 233);
        button.Click += (_, _) => action();
        return button;
    }

    public MainForm(bool test = false)
    {
        this.test = test;
        Text = "AGY 账号切换  ·  Windows 预览版";
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath) ?? SystemIcons.Application;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.FromArgb(245, 248, 252);
        ForeColor = Color.FromArgb(24, 44, 72);
        Font = new Font("Microsoft YaHei UI", 10);
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(790, 525);
        MinimumSize = new Size(760, 530);
        var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 7, Padding = new Padding(19) };
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        foreach (int h in new[] { 45, 36, 0, 56, 13, 60, 56 })
            grid.RowStyles.Add(h == 0 ? new RowStyle(SizeType.Percent, 100) : new RowStyle(SizeType.Absolute, h));
        Controls.Add(grid);
        grid.Controls.Add(new Label { Text = "Antigravity 账号", Font = new Font(Font.FontFamily, 16, FontStyle.Bold), AutoSize = true }, 0, 0);
        grid.Controls.Add(current, 0, 1);
        list.Columns.Add("名称", 165);
        list.Columns.Add("Google 邮箱", 340);
        list.Columns.Add("Chrome 个人资料", 190);
        grid.Controls.Add(list, 0, 2);
        var tools = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false };
        tools.Controls.AddRange([add = Make("添加账号", () => Edit(null)), edit = Make("编辑", () => Edit(Selected)),
            remove = Make("删除", Remove), open = Make("打开资料", Open), confirm]);
        grid.Controls.Add(tools, 0, 3);
        grid.Controls.Add(progress, 0, 4);
        grid.Controls.Add(status, 0, 5);
        var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false };
        actions.Controls.AddRange([start = Make("切换到所选账号", () => Begin(Selected), true),
            check = Make("检测当前账号", () => Begin(null)), cancel = Make("取消", () => operation?.Cancel()),
            recopy = Make("重新复制", () => runner?.Recopy()), refresh = Make("重新检测", () => runner?.Refresh()),
            Make("隐藏到托盘", Hide)]);
        grid.Controls.Add(actions, 0, 6);
        tray = new NotifyIcon { Text = "AGY 账号切换", Icon = Icon, Visible = !test, ContextMenuStrip = menu };
        tray.DoubleClick += (_, _) => Reveal();
        menu.Opening += (_, e) => { BuildMenu(); e.Cancel = false; };
        tray.BalloonTipClicked += (_, _) => Reveal();
        list.SelectedIndexChanged += (_, _) => UpdateButtons();
        list.DoubleClick += (_, _) => { if (start.Enabled) Begin(Selected); };
        if (!test)
        {
            confirm.Checked = File.Exists(ConsentPath);
            confirm.Click += (_, _) => SaveConsent();
            try { store.Load(); }
            catch (Exception) { status.Text = @"无法读取 %LOCALAPPDATA%\AgyAccountSwitcher\accounts.json。为保护原文件，已暂停编辑。"; }
        }
        Reload();
    }

    void BuildMenu()
    {
        foreach (var item in menu.Items.Cast<ToolStripItem>().ToArray()) item.Dispose();
        menu.Items.Add("管理账号与进度", null, (_, _) => Reveal());
        menu.Items.Add("检测当前账号", null, (_, _) => Begin(null)).Enabled = operation == null;
        menu.Items.Add(new ToolStripSeparator());
        foreach (var a in store.Items)
            menu.Items.Add($"{a.Name}  ·  {a.Email}".Replace("&", "&&"), null, (_, _) => Begin(a)).Enabled = operation == null;
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("退出工具", null, (_, _) => { exiting = true; if (operation != null) operation.Cancel(); else Close(); });
    }

    void SaveConsent()
    {
        if (confirm.Checked && MessageBox.Show(this, "请确认你从 Google 下载了 Antigravity。仅在签名、会话、标签页与邮箱匹配时，自动点击来源确认页的「登录」。",
            "启用自动确认？", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK)
        { confirm.Checked = false; return; }
        try
        {
            Directory.CreateDirectory(Home);
            if (confirm.Checked) File.WriteAllText(ConsentPath, "enabled"); else File.Delete(ConsentPath);
        }
        catch (Exception) { confirm.Checked = File.Exists(ConsentPath); status.Text = "设置保存失败，请检查本地目录权限。"; }
    }

    void Reload(Guid? select = null)
    {
        list.Items.Clear();
        foreach (var item in store.Items)
        {
            var row = new ListViewItem([item.Name, item.Email, item.ChromeProfileDirectory]) { Tag = item };
            list.Items.Add(row);
            if (item.Id == select) row.Selected = true;
        }
        if (list.SelectedItems.Count == 0 && list.Items.Count > 0) list.Items[0].Selected = true;
        if (store.Loaded) status.Text = list.Items.Count == 0 ? "先添加账号，将邮箱与 Chrome 个人资料对应。" : "选择账号切换，或检测当前桌面端邮箱。";
        UpdateButtons();
    }

    void UpdateButtons()
    {
        bool idle = operation == null;
        add.Enabled = idle && store.Loaded;
        list.Enabled = confirm.Enabled = check.Enabled = idle;
        edit.Enabled = remove.Enabled = open.Enabled = start.Enabled = idle && Selected != null;
        cancel.Visible = refresh.Visible = !idle;
        if (idle) recopy.Visible = false;
    }

    void Edit(Account? old)
    {
        using var dialog = new AccountEditor(profiles, old, store.Save);
        if (dialog.ShowDialog(this) == DialogResult.OK) Reload(dialog.Id);
    }

    void Remove()
    {
        if (Selected is not { } account || MessageBox.Show(this, $"删除 {account.Name} 的本地映射？Chrome 资料不会被删除。",
            "删除映射", MessageBoxButtons.OKCancel) != DialogResult.OK) return;
        try { store.Delete(account.Id); Reload(); }
        catch (Exception) { status.Text = "删除失败，请检查文件权限或重新加载账号列表。"; }
    }

    void Open()
    {
        try { new Runner(this, profiles, Selected, false, new Progress<Update>()).OpenProfile(); }
        catch (Problem ex) { status.Text = ex.Message; }
        catch (Exception) { status.Text = "无法打开 Chrome，请检查安装位置。"; }
    }

    async void Begin(Account? target)
    {
        if (operation != null) return;
        Reveal();
        if (target != null && MessageBox.Show(this, $"切换到 {target.Email}（{target.ChromeProfileDirectory}）？\n如当前账号不同，将退出原账号。请先保存正在进行的工作。",
            "确认切换", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
        using var source = new CancellationTokenSource();
        operation = source;
        UpdateButtons();
        current.Text = target == null ? "正在检测当前账号…" : "目标账号    " + target.Email;
        status.Text = "正在核对应用和桌面端账号…";
        progress.Value = 1;
        var reporter = new Progress<Update>(u =>
        {
            if (operation != source) return;
            status.Text = u.Text;
            recopy.Visible = u.Phase == Step.Copy;
            progress.Value = u.Phase switch { Step.Inspect => 1, Step.Logout or Step.Confirm => 2, Step.Login or Step.Copy => 3, _ => 4 };
        });
        runner = new Runner(this, profiles, target, confirm.Checked, reporter);
        string summary = "当前账号未核实";
        bool ok = false;
        try
        {
            var result = await Task.Run(() => runner.Run(source.Token), source.Token);
            ok = result.Ok;
            status.Text = result.Text;
            if (result.Current != null) summary = "桌面端账号    " + result.Current;
            else if (ok) summary = "桌面端尚未登录";
        }
        catch (OperationCanceledException) { status.Text = "已取消。已发出的登录或退出请求仍可能完成。"; }
        catch (Problem ex) { status.Text = ex.Message; }
        catch (Exception) { status.Text = "无法完成操作，请检查应用窗口、系统权限和登录页后重试。"; }
        finally
        {
            operation = null;
            runner = null;
            current.Text = summary;
            progress.Value = ok ? 4 : 0;
            UpdateButtons();
            if (exiting) Close();
            else if (!Visible) tray.ShowBalloonTip(4000, "AGY 账号切换", status.Text, ok ? ToolTipIcon.Info : ToolTipIcon.Warning);
        }
    }

    void Reveal() { Show(); WindowState = FormWindowState.Normal; Activate(); }
    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!test && (!exiting || operation != null) && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); }
        else { operation?.Cancel(); tray.Dispose(); menu.Dispose(); }
        base.OnFormClosing(e);
    }
}
