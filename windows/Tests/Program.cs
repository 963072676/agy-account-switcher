using Agy;
using System.Text.Json;

int count = 0;
void Check(bool ok, string name)
{
    if (!ok) throw new Exception("Failed: " + name);
    Console.WriteLine("PASS " + name);
    count++;
}
bool Throws<T>(Action action) where T : Exception
{
    try { action(); return false; } catch (T) { return true; }
}

const string target = "test@example.org";
const string other = "other@example.org";
string root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString());
Directory.CreateDirectory(root);
try
{
    var profiles = new Profiles(root);
    foreach (string profile in new[] { "Default", "Profile 1", "Profile 3" })
    {
        Directory.CreateDirectory(Path.Combine(root, profile));
        File.WriteAllText(Path.Combine(root, profile, "Preferences"), "{}");
    }
    File.WriteAllText(Path.Combine(root, "Local State"), """
        {"profile":{"info_cache":{"Default":{"name":"Personal","user_name":"test@example.org"},
        "Profile 3":{"is_ephemeral":true},"Profile 1":{"name":"Personal"},"Profile 2":{},"Guest Profile":{},"../../":{}}}}
        """);
    var found = profiles.Discover().ToArray();
    Check(found.Length == 2 && found[0].Email == target && found[1].Directory == "Profile 1", "profile cache and same-name profiles");
    Check(!profiles.Exists("Profile 2"), "no automatic profile creation");
    Check(new[] { "", @"..\Default", "Default.", "./Default", "Default ", "D:foo", "--guest", "Profile 2\n" }.All(d => !Profiles.ValidDirectory(d)), "path/argument safety");
    string file = Path.Combine(root, "accounts.json");
    var store = new AccountStore(file);
    store.Load();
    var account = new Account(Guid.NewGuid(), "Personal", target, "Default");
    store.Save(account);
    Check(File.ReadAllText(file).Contains("chromeProfileDirectory"), "Mac JSON fields");
    store.Load();
    Check(store.Items.Single() == account, "roundtrip");
    Check(Throws<InvalidDataException>(() => store.Save(account with { Id = Guid.NewGuid(), Email = target.ToUpperInvariant() })), "duplicate address");
    Check(Throws<InvalidDataException>(() => store.Save(account with { Email = "test@bad" })), "invalid address");
    store.Save(account with { Name = "Updated" });
    Check(store.Items.Single().Name == "Updated", "edit");
    store.Delete(account.Id);
    Check(store.Items.Count == 0, "remove mapping only");
    File.WriteAllText(file, "{bad");
    Check(Throws<InvalidDataException>(() => store.Save(account)), "external changes");
    Check(Throws<JsonException>(store.Load) && Throws<InvalidDataException>(() => store.Save(account)) && File.ReadAllText(file) == "{bad", "protect broken JSON");
}
finally { Directory.Delete(root, true); }

const string state = "0123456789abcdef";
const string client = "test.apps.googleusercontent.com";
const string google = "https://accounts.google.com";
const string binding = "state=" + state + "&client_id=" + client;
const string raw = google + "/o/oauth2/v2/auth?" + binding + "&response_type=code&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fauth%2Fcallback";
var link = AuthLink.Parse(raw)!;
Check(link.Url == raw && link.Matches(raw), "intact desktop OAuth link");
Check(!link.NativeRequest && !link.RoutineConsent, "unknown client cannot approve consent");
foreach (string invalid in new[] { raw.Replace(google, google + ".invalid"), raw.Replace("https:", "http:"),
    raw.Replace("localhost", "evil.example.org"), raw.Replace("localhost", "localhost%40evil.example.org"),
    raw + "&state=other", raw + "&%63lient_id=bad", raw + "#x", raw + "\n--guest", raw.Replace("code", "token") })
    Check(AuthLink.Parse(invalid) == null, "invalid link rejected");
Check(link.Matches(google + "/chooser?continue=" + Uri.EscapeDataString("/login?" + binding)), "same-host nested state");
Check(!link.Matches(google + "/chooser?state=fake&continue=" + Uri.EscapeDataString(raw)), "conflicting state");
Check(!link.Matches(google + "/chooser?continue=" + Uri.EscapeDataString("https://example.org/?" + binding)), "external state");
Check(!link.Matches(google + "/chooser?continue=" + Uri.EscapeDataString("/login?state=" + state) +
    "&next=" + Uri.EscapeDataString("/login?client_id=" + client)), "sibling state");
Check(!link.Matches(raw.Replace(state, "old")), "stale request");

Node Group(params Node[] children) => new("", Role.Group, children);
Node Text(string label) => new(label, Role.Text);
Node Button(string label) => new(label, Role.Button);
Node Signed(string email) => Group(Text("账号"), Text(email), Button("退出登录"));
var login = Group(Text("Welcome to Antigravity!"), Button("Sign in with Google"));
var copy = Group(Text("Antigravity"), Button("Copy sign-in link"));
var flow = new SwitchFlow(null);
Check(flow.Next(Signed(other)).Current == other && flow.Phase == Step.Inspect, "read only");
Check(flow.Next(login).Kind == ActionKind.Finish, "signed out check");
Check(new SwitchFlow(target).Next(Signed(target.ToUpperInvariant())).Kind == ActionKind.Finish, "already current");
Check(new SwitchFlow(target).Next(Group(Signed(other), Signed(target))).Kind == ActionKind.Fail, "multiple accounts");
Check(new SwitchFlow(target).Next(Group(Text("Account"), Text(other), Text(target), Button("Sign out"))).Kind == ActionKind.Fail, "ambiguous sign out");
Check(new SwitchFlow(target).Next(Group(Text(other), Button("Sign out"))).Kind == ActionKind.Fail, "unscoped logout");
flow = new SwitchFlow(target);
Check(flow.Next(Signed(other)).Kind == ActionKind.Wait && flow.Next(Signed("changed@example.org")).Kind == ActionKind.Fail, "changed account");
flow = new SwitchFlow(target);
var sidebar = Group(Text("New conversation"), Button("Settings"));
Check(flow.Next(sidebar).Kind == ActionKind.Click && flow.Next(sidebar).Kind == ActionKind.Wait, "settings clicked once");
Check(flow.Next(Group(Button("General"), Button("Models"), Button(other))).Kind == ActionKind.Click, "profile navigation");
flow.Next(Signed(other));
Check(flow.Next(Signed(other)).Control?.Label == "退出登录", "recheck before logout");
Check(flow.Next(Signed(other)).Kind == ActionKind.Wait, "no second logout");
var danger = new Node("Sign out and delete", Role.Dialog, Button("Yes"));
Check(flow.Next(danger).Kind == ActionKind.Wait, "never confirm delete");
var confirm = new Node("Sign out?", Role.Dialog, Button("Yes"));
Check(flow.Next(confirm).Kind == ActionKind.Click && flow.Next(confirm).Kind == ActionKind.Wait, "single confirmation");
Check(flow.Next(login).Kind == ActionKind.Click && flow.Next(login).Kind == ActionKind.Wait, "single login");
Check(flow.Next(copy).Kind == ActionKind.Copy && flow.Next(copy).Kind == ActionKind.Wait, "copy once");
flow.RetryCopy();
Check(flow.Next(copy).Kind == ActionKind.Copy, "explicit retry");
flow.BrowserOpened();
Check(flow.Next(copy).Kind == ActionKind.Wait, "no copy while verifying");
Check(flow.Next(Signed(other)).Kind == ActionKind.Wait && flow.Next(Signed(other)).Kind == ActionKind.Fail, "mismatch never signs out again");
flow = new SwitchFlow(target);
flow.Next(copy);
flow.BrowserOpened();
Check(flow.Next(Signed(target)).Current == target, "verified login");
var location = Group(Text("Not currently available in your location"), Button("Switch accounts to continue"));
Check(flow.Next(location).Kind == ActionKind.Fail, "location failure during verification");
Check(new SwitchFlow(null).Next(location).Kind == ActionKind.Fail, "read-only does not recover");
Check(new SwitchFlow(target).Next(location).Kind == ActionKind.Click, "recover on explicit switch");
Check(new SwitchFlow(target).Next(Group(Text("This account is ineligible to use Antigravity"))).Kind == ActionKind.Fail, "ineligible");

var chooser = Group(Text("Choose an account"), Text("Google Antigravity"), Button(target), Button(other));
Check(GooglePage.Pick(chooser, target)?.Label == target, "choose exact address");
Check(GooglePage.Pick(Group(chooser, Text("验证您的身份")), target) == null, "human verification");
Check(GooglePage.Pick(Group(chooser, Button(target)), target) == null, "duplicate chooser");
Check(GooglePage.Pick(Group(Text("Choose an account"), Button(target)), target) == null, "wrong app");
var native = Group(new Node("确定您是从 Google 下载了此应用", Role.Heading), Text("Google Antigravity"), Text(target), Button("登录"));
Check(GooglePage.Consent(native, target, true) != null && GooglePage.Consent(native, other, true) == null, "source confirmation account");
Check(GooglePage.Consent(Group(native, Text("访问权限")), target, true) == null, "unexpected scope");
var browser = new BrowserFlow(link, target, true);
Check(browser.Next(raw, "tab1", chooser, 1).Kind == ActionKind.Click && browser.Next(raw, "tab1", chooser, 2).Kind == ActionKind.Wait, "single choice");
Check(browser.Next(raw, "tab2", native, 3).Kind == ActionKind.Wait, "changed tab");
Check(new BrowserFlow(link, target, true).Next(raw.Replace(state, "invalid"), "tab", chooser, 0).Kind == ActionKind.Wait, "unbound chooser");
flow = new SwitchFlow(target);
flow.Next(location);
Check(flow.Next(copy).Kind == ActionKind.Copy, "recover straight to copy");
flow.BrowserOpened();
Check(flow.Next(location).Kind == ActionKind.Fail, "report repeated location error after recovery");
browser = new BrowserFlow(link, target, true);
Check(browser.Next(raw, "tab", Group(chooser, new Node("", Role.Password)), 0).Kind == ActionKind.Wait
    && browser.Next(raw, "tab", chooser, 1).Kind == ActionKind.Wait, "password prompt permanently pauses browser clicks");
Console.WriteLine($"{count} checks passed.");
