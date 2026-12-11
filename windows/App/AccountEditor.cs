namespace Agy;

internal sealed class AccountEditor : Form
{
    public Guid Id { get; }

    public AccountEditor(Profiles profiles, Account? item, Action<Account> save)
    {
        Id = item?.Id ?? Guid.NewGuid();
        Text = item == null ? "添加账号" : "编辑账号";
        ClientSize = new Size(556, 360);
        StartPosition = FormStartPosition.CenterParent;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font("Microsoft YaHei UI", 10);
        BackColor = Color.White;
        var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 6, Padding = new Padding(16) };
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 125));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        Controls.Add(grid);
        var choices = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, DropDownWidth = 510 };
        var name = new TextBox { Text = item?.Name ?? "", MaxLength = 100 };
        var email = new TextBox { Text = item?.Email ?? "", MaxLength = 254 };
        var directory = new TextBox { Text = item?.ChromeProfileDirectory ?? "", PlaceholderText = "Default 或 Profile 2" };
        var message = new Label { Dock = DockStyle.Fill, Text = "可选择已有资料或手动填写目录。请核对资料中登录的邮箱。", ForeColor = Color.DimGray };
        void Row(int i, string title, Control input)
        {
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            grid.Controls.Add(new Label { Text = title, AutoSize = true, Anchor = AnchorStyles.Left }, 0, i);
            input.Anchor = AnchorStyles.Left | AnchorStyles.Right;
            grid.Controls.Add(input, 1, i);
        }
        Row(0, "Chrome 资料", choices);
        Row(1, "资料目录", directory);
        Row(2, "账号名称", name);
        Row(3, "Google 邮箱", email);
        try
        {
            choices.Items.AddRange(profiles.Discover().OrderBy(p => p.Directory).ToArray());
            choices.SelectedItem = choices.Items.OfType<Profile>().FirstOrDefault(p => p.Directory == directory.Text);
        }
        catch (Exception) { message.Text = "未能读取 Chrome 资料列表，请手动填写目录。可在 chrome://version 查看个人资料路径的最后一段。"; }
        choices.SelectionChangeCommitted += (_, _) =>
        {
            if (choices.SelectedItem is not Profile p) return;
            directory.Text = p.Directory;
            if (item == null) { name.Text = p.Name; email.Text = p.Email ?? ""; }
        };
        grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        grid.Controls.Add(message, 0, 4);
        grid.SetColumnSpan(message, 2);
        var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
        var ok = MainForm.Make("保存", () =>
        {
            try
            {
                var next = new Account(Id, name.Text.Trim(), email.Text.Trim(), directory.Text.Trim());
                next.Validate();
                if (!profiles.Exists(next.ChromeProfileDirectory)) throw new InvalidDataException("资料目录不可用，请先在 Chrome 中打开该资料。");
                save(next);
                DialogResult = DialogResult.OK;
            }
            catch (InvalidDataException ex) { message.Text = ex.Message; }
            catch (Exception) { message.Text = "账号保存失败，请检查本地文件权限。"; }
        }, true);
        var cancel = MainForm.Make("取消", () => DialogResult = DialogResult.Cancel);
        actions.Controls.AddRange([ok, cancel]);
        grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
        grid.Controls.Add(actions, 0, 5);
        grid.SetColumnSpan(actions, 2);
        AcceptButton = ok;
        CancelButton = cancel;
    }
}
