using System.Runtime.InteropServices;
using System.Text;
using Interop.UIAutomationClient;
using static Interop.UIAutomationClient.UIA_PropertyIds;
using static Interop.UIAutomationClient.UIA_ControlTypeIds;
using static Interop.UIAutomationClient.UIA_PatternIds;

namespace Agy;

internal static class Windows
{
    delegate bool Callback(nint window, nint param);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback, nint param);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(nint window, StringBuilder buffer, int count);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(nint window, out int pid);
    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern nint GetClipboardOwner();

    public static int Pid(nint window)
    {
        GetWindowThreadProcessId(window, out int pid);
        return pid;
    }

    public static HashSet<nint> List(string exe, bool includeHidden = false)
    {
        HashSet<nint> result = [];
        var buffer = new StringBuilder(256);
        if (!EnumWindows((hwnd, _) =>
        {
            if ((includeHidden || IsWindowVisible(hwnd)) && GetClassNameW(hwnd, buffer, 256) > 0 &&
                buffer.ToString().StartsWith("Chrome_WidgetWin_", StringComparison.Ordinal) && Trust.IsProcess(Pid(hwnd), exe))
                result.Add(hwnd);
            return true;
        }, 0)) throw new Problem("无法枚举应用窗口，请重试。");
        return result;
    }
}

// Use a short-lived snapshot per action. Do not fetch values from text inputs or nested web content.
internal sealed class Automation
{
    readonly IUIAutomation2 client = new CUIAutomation8();
    readonly IUIAutomationCacheRequest cache;

    public Automation()
    {
        client.ConnectionTimeout = 2500;
        client.TransactionTimeout = 4000;
        cache = client.CreateCacheRequest();
        cache.TreeFilter = client.RawViewCondition;
        cache.TreeScope = TreeScope.TreeScope_Subtree;
        foreach (var id in new[] { UIA_ControlTypePropertyId, UIA_NamePropertyId, UIA_IsEnabledPropertyId,
            UIA_IsOffscreenPropertyId, UIA_IsPasswordPropertyId, UIA_IsDialogPropertyId, UIA_HeadingLevelPropertyId })
            cache.AddProperty(id);
    }

    public Snapshot Read(nint window, Func<string, bool> trust, bool fixture = false)
    {
        var root = client.ElementFromHandleBuildCache(window, cache);
        return new Snapshot(window, root, trust, fixture);
    }
}

internal sealed class Snapshot
{
    readonly nint window;
    readonly int pid;
    readonly Func<string, bool> trust;
    readonly Dictionary<Node, IUIAutomationElement> controls = [];
    readonly List<IUIAutomationElement> documents = [], tabs = [];
    readonly IUIAutomationElement document;
    readonly string url;
    readonly bool fixture;
    int visited;
    public Node Root { get; }
    public string Url => url;
    public int TabCount => tabs.Count;
    public string Tab => tabs.Count == 1 ? string.Join(".", tabs[0].GetRuntimeId()) : "";

    public Snapshot(nint window, IUIAutomationElement root, Func<string, bool> trust, bool fixture)
    {
        this.window = window;
        pid = Windows.Pid(window);
        this.trust = trust;
        this.fixture = fixture;
        if (fixture)
        {
            if (pid != Environment.ProcessId) throw new InvalidOperationException();
            document = root;
            url = "";
        }
        else
        {
            Collect(root, 0);
            // Chromium can publish multiple auxiliary documents for a single tab.
            // Only descend into the sole top-level document bound to the app/session.
            var candidates = documents.Select(doc => (Element: doc, Address: Address(doc))).ToArray();
            var matches = candidates.Where(candidate => trust(candidate.Address)).ToArray();
            if (matches.Length != 1)
            {
                var reason = matches.Length > 1 ? ReadFailure.AmbiguousDocument :
                    candidates.Length == 0 ? ReadFailure.NoDocument :
                    candidates.All(c => c.Address.Length == 0) ? ReadFailure.AddressPending : ReadFailure.NoBinding;
                throw new Problem($"无法唯一识别应用页面（匹配 {matches.Length}/{documents.Count}），请只保留一个主窗口并打开账号页。",
                    reason, documents.Count, matches.Length, Tab);
            }
            document = matches[0].Element;
            url = matches[0].Address;
        }
        Root = Build(document, 0) ?? throw new Problem("窗口处于隐藏状态，请恢复窗口后重试。");
    }

    static string Address(IUIAutomationElement doc)
    {
        foreach (var id in new[] { UIA_ValueValuePropertyId, UIA_LegacyIAccessibleValuePropertyId })
            if (doc.GetCurrentPropertyValue(id) is string { Length: > 0 } s) return s;
        if (doc.GetCurrentPattern(UIA_ValuePatternId) is IUIAutomationValuePattern value && value.CurrentValue is { Length: > 0 } url)
            return url;
        if (doc.GetCurrentPattern(UIA_LegacyIAccessiblePatternId) is IUIAutomationLegacyIAccessiblePattern legacy)
            return legacy.CurrentValue ?? "";
        return "";
    }

    IEnumerable<IUIAutomationElement> Children(IUIAutomationElement el, int depth)
    {
        if (++visited > 5000 || depth > 128) throw new Problem("页面过大，无法安全识别控件，请关闭无关页面后重试。", ReadFailure.TreeLimit);
        var list = el.GetCachedChildren();
        if (list != null)
            for (int i = 0; i < list.Length; i++) yield return list.GetElement(i);
    }

    void Collect(IUIAutomationElement el, int depth)
    {
        if (el.CachedControlType == UIA_DocumentControlTypeId)
        {
            if (el.CachedIsOffscreen == 0) documents.Add(el);
            return;
        }
        if (el.CachedControlType == UIA_TabItemControlTypeId) tabs.Add(el);
        foreach (var child in Children(el, depth)) Collect(child, depth + 1);
    }

    Node? Build(IUIAutomationElement el, int depth)
    {
        int type = el.CachedControlType;
        if (el.CachedIsPassword != 0) return new Node("", Role.Password);
        if (depth > 0 && type == UIA_DocumentControlTypeId || type == UIA_EditControlTypeId)
            return null;
        bool visible = el.CachedIsOffscreen == 0;
        var role = type switch
        {
            UIA_ButtonControlTypeId or UIA_RadioButtonControlTypeId => Role.Button,
            UIA_HyperlinkControlTypeId => Role.Link,
            UIA_MenuItemControlTypeId => Role.Menu,
            UIA_TabItemControlTypeId => Role.Tab,
            UIA_TextControlTypeId => Role.Text,
            UIA_WindowControlTypeId => Role.Dialog,
            _ => Role.Group
        };
        if (el.GetCachedPropertyValue(UIA_IsDialogPropertyId) is true) role = Role.Dialog;
        if (el.GetCachedPropertyValue(UIA_HeadingLevelPropertyId) is int h && h > UIA_HeadingLevelIds.HeadingLevel_None)
            role = Role.Heading;
        if (!visible || el.CachedIsEnabled == 0) role = Role.Group;
        string name = visible && el.CachedName is { Length: < 2000 } s ? s : "";
        var children = Children(el, depth).Select(c => Build(c, depth + 1)).OfType<Node>().ToArray();
        var node = new Node(name, role, children);
        if (node.Actionable) controls[node] = el;
        return node;
    }

    public void Click(Node node, CancellationToken token)
    {
        var element = controls[node];
        if (Windows.Pid(window) != pid || !fixture && (Address(document) != url || !trust(url)) ||
            element.CurrentIsEnabled == 0 || element.CurrentIsOffscreen != 0 ||
            element.CurrentName.Trim().ToLowerInvariant() != node.Label)
            throw new Problem("界面已变化，未点击。请核对后重试。", ReadFailure.StaleControl);
        if (element.GetCurrentPattern(UIA_InvokePatternId) is IUIAutomationInvokePattern invoke)
        {
            token.ThrowIfCancellationRequested();
            invoke.Invoke();
        }
        else if (node.Role == Role.Tab && element.GetCurrentPattern(UIA_SelectionItemPatternId) is IUIAutomationSelectionItemPattern tab)
        {
            token.ThrowIfCancellationRequested();
            tab.Select();
        }
        else throw new Problem("该控件不支持自动操作，请在对应窗口手动继续。", ReadFailure.UnsupportedControl);
    }
}
