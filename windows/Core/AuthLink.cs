using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace Agy;

public enum NativeCheck
{
    Ok, Client, Callback, ChallengeMethod, Challenge, Scopes, NotGoogle, NotNativePage,
    Query, QueryCount, PageClient, FlowName, RequestPath, MissingPart, MissingAs, AccountIndex
}

public enum DocumentKind { Empty, Auxiliary, External, OtherGoogle, Native, NativeEmptyFragment, NativeFragment, InvalidGoogle }

public sealed class AuthLink
{
    const string Api = "https://www.googleapis.com/auth/";
    const string ClientHash = "bf00c418024ba6bf606ccdc37120976e41bc429dd1d46ecf16a729aa532626ea";
    public string Url { get; }
    readonly string client, state;
    public NativeCheck RequestCheck { get; }
    public bool NativeRequest => RequestCheck == NativeCheck.Ok;
    public bool HasBinding => state.Length >= 16;
    public bool RoutineConsent { get; }

    AuthLink(string url, Dictionary<string, string> fields, Uri destination)
    {
        Url = url;
        client = fields["client_id"];
        state = fields.GetValueOrDefault("state", "");
        var scopes = fields.GetValueOrDefault("scope", "").Split(' ', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
        var knownClient = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(client))) == ClientHash;
        RequestCheck = !knownClient ? NativeCheck.Client :
            destination.Scheme != "http" || destination.Host != "localhost" ||
            destination.Port <= 0 || destination.PathAndQuery != "/auth/callback" ? NativeCheck.Callback :
            fields.GetValueOrDefault("code_challenge_method") != "S256" ? NativeCheck.ChallengeMethod :
            !Regex.IsMatch(fields.GetValueOrDefault("code_challenge", ""), @"\A[a-zA-Z0-9_-]{43}\z") ? NativeCheck.Challenge :
            !scopes.SetEquals(new[] { "cloud-platform", "userinfo.email", "userinfo.profile", "cclog",
                "experimentsandconfigs", "aicode" }.Select(s => Api + s)) ? NativeCheck.Scopes : NativeCheck.Ok;
        RoutineConsent = knownClient && scopes.Contains(Api + "aicode") &&
            scopes.IsSubsetOf(["openid", "email", "profile", Api + "userinfo.email", Api + "userinfo.profile", Api + "aicode"]);
    }

    static bool Google(string raw, out Uri uri)
    {
        uri = null!;
        return raw.Length is > 0 and < 16384 && !raw.Any(c => char.IsControl(c) || char.IsWhiteSpace(c) || c is '\\' or '#')
            && Regex.IsMatch(raw, @"\Ahttps://accounts\.google\.com(:443)?/", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)
            && Uri.TryCreate(raw, UriKind.Absolute, out uri!) && uri.IsDefaultPort && uri.Host == "accounts.google.com"
            && uri.UserInfo.Length == 0;
    }

    static Dictionary<string, string>? Query(Uri uri)
    {
        var fields = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (string part in uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            string[] pair = part.Split('=', 2);
            if (pair.Length != 2 || !fields.TryAdd(WebUtility.UrlDecode(pair[0]), WebUtility.UrlDecode(pair[1]))) return null;
        }
        return fields;
    }

    public static AuthLink? Parse(string raw)
    {
        raw = raw.Trim();
        if (!Google(raw, out var uri) || uri.AbsolutePath is not ("/o/oauth2/auth" or "/o/oauth2/v2/auth")
            || Query(uri) is not { } fields || fields.GetValueOrDefault("response_type") != "code"
            || !Regex.IsMatch(fields.GetValueOrDefault("client_id", ""), @"\A[a-zA-Z0-9._-]+\.apps\.googleusercontent\.com\z")
            || !fields.TryGetValue("redirect_uri", out var redirect)
            || !Regex.IsMatch(redirect, @"\A(https://antigravity\.google(:443)?|http://(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?)(/|$)")
            || redirect.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c is '\\' or '#')
            || !Uri.TryCreate(redirect, UriKind.Absolute, out var destination)
            || destination.Port <= 0 || destination.UserInfo != "") return null;
        return new AuthLink(raw, fields, destination);
    }

    public bool Matches(string page)
    {
        if (!HasBinding) return false;
        // State and client must occur on the same chain, never in sibling links.
        var queue = new Queue<(string Url, bool State, bool Client)>();
        queue.Enqueue((page, false, false));
        for (int i = 0; i < 32 && queue.TryDequeue(out var next); i++)
        {
            if (!Google(next.Url, out var uri) || Query(uri) is not { } query) continue;
            if (query.GetValueOrDefault("client_id", client) != client || query.GetValueOrDefault("state", state) != state) continue;
            bool hasState = next.State || query.ContainsKey("state");
            bool hasClient = next.Client || query.ContainsKey("client_id");
            if (hasClient && hasState) return true;
            foreach (var key in new[] { "continue", "redirect", "next" })
            {
                if (!query.TryGetValue(key, out string? child) || !child.Contains('?')) continue;
                if (child.StartsWith('/') && !child.StartsWith("//", StringComparison.Ordinal)) child = "https://accounts.google.com" + child;
                queue.Enqueue((child, hasState, hasClient));
            }
        }
        return false;
    }

    public bool NativePage(string page) => CheckNativePage(page) == NativeCheck.Ok;

    public static DocumentKind Classify(string page)
    {
        if (string.IsNullOrEmpty(page)) return DocumentKind.Empty;
        if (page == "about:blank" || page.StartsWith("chrome://", StringComparison.Ordinal) ||
            page.StartsWith("chrome-untrusted://", StringComparison.Ordinal) ||
            page.StartsWith("chrome-extension://", StringComparison.Ordinal)) return DocumentKind.Auxiliary;
        if (!Uri.TryCreate(page, UriKind.Absolute, out var uri) ||
            uri.Host != "accounts.google.com" || uri.Scheme != "https") return DocumentKind.External;
        if (uri.AbsolutePath == "/signin/oauth/v3/firstparty/nativeapp")
            return uri.Fragment switch { "" => DocumentKind.Native, "#" => DocumentKind.NativeEmptyFragment, _ => DocumentKind.NativeFragment };
        return Google(page, out _) ? DocumentKind.OtherGoogle : DocumentKind.InvalidGoogle;
    }

    public NativeCheck CheckNativePage(string page) => CheckNativePage(page, client, RequestCheck);

    internal static NativeCheck CheckNativePage(string page, string expectedClient, NativeCheck requestCheck)
    {
        // Chrome's Windows accessibility provider can append a single empty
        // fragment to the native confirmation page. Keep the original URL
        // for the click-time equality check. Never normalize OAuth requests.
        if (page.EndsWith('#') && page.IndexOf('#') == page.Length - 1)
            page = page[..^1];
        if (!Google(page, out var uri)) return NativeCheck.NotGoogle;
        if (uri.AbsolutePath != "/signin/oauth/v3/firstparty/nativeapp") return NativeCheck.NotNativePage;
        if (requestCheck != NativeCheck.Ok) return requestCheck;
        if (Query(uri) is not { } q) return NativeCheck.Query;
        if (q.Count != 6) return NativeCheck.QueryCount;
        if (q.GetValueOrDefault("client_id") != expectedClient) return NativeCheck.PageClient;
        if (q.GetValueOrDefault("flowName") != "GeneralOAuthFlow") return NativeCheck.FlowName;
        if (q.GetValueOrDefault("requestPath") != "/signin/oauth/v3/consent") return NativeCheck.RequestPath;
        if (string.IsNullOrEmpty(q.GetValueOrDefault("part"))) return NativeCheck.MissingPart;
        if (string.IsNullOrEmpty(q.GetValueOrDefault("as"))) return NativeCheck.MissingAs;
        if (!Regex.IsMatch(q.GetValueOrDefault("authuser", ""), @"\A[0-9]+\z")) return NativeCheck.AccountIndex;
        return NativeCheck.Ok;
    }
}
