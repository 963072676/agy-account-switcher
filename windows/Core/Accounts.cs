using System.Text.Json;
using System.Text.RegularExpressions;

namespace Agy;

public sealed record Account(Guid Id, string Name, string Email, string ChromeProfileDirectory)
{
    static readonly Regex EmailPattern = new(
        @"[A-Za-z0-9.!#$%&'*+/=?^_{}|~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+",
        RegexOptions.NonBacktracking);

    public static IEnumerable<string> Emails(string text) =>
        EmailPattern.Matches(text).Select(m => m.Value.ToLowerInvariant());

    public static bool ValidEmail(string? email) => email is { Length: > 0 and <= 254 }
        && EmailPattern.Match(email).Length == email.Length;

    public void Validate()
    {
        if (Id == Guid.Empty || string.IsNullOrWhiteSpace(Name) || Name.Length > 100 || Name.Any(char.IsControl))
            throw new InvalidDataException("请填写账号名称（最多 100 个字符）。");
        if (!ValidEmail(Email)) throw new InvalidDataException("请填写完整的 Google 账号邮箱。");
        if (!Profiles.ValidDirectory(ChromeProfileDirectory))
            throw new InvalidDataException("请填写 Chrome 资料目录，如 Default 或 Profile 2。");
    }
}

public sealed class AccountStore(string path)
{
    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true };
    byte[]? original;
    public IReadOnlyList<Account> Items { get; private set; } = [];
    public bool Loaded { get; private set; }

    public void Load()
    {
        Loaded = false;
        original = Read();
        Account[] items = original == null ? [] :
            JsonSerializer.Deserialize<Account[]>(original, Json) ?? throw new InvalidDataException();
        Validate(items);
        Items = items;
        Loaded = true;
    }

    static void Validate(IEnumerable<Account> items)
    {
        var ids = new HashSet<Guid>();
        var emails = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in items)
        {
            if (item == null) throw new InvalidDataException();
            item.Validate();
            if (!ids.Add(item.Id) || !emails.Add(item.Email))
                throw new InvalidDataException("该邮箱已添加，请编辑现有账号。");
        }
    }

    public void Save(Account item)
    {
        var next = Items.ToList();
        int index = next.FindIndex(a => a.Id == item.Id);
        if (index < 0) next.Add(item); else next[index] = item;
        Write(next);
    }

    public void Delete(Guid id) => Write(Items.Where(a => a.Id != id).ToList());

    byte[]? Read()
    {
        try { return File.ReadAllBytes(path); }
        catch (Exception ex) when (ex is DirectoryNotFoundException or FileNotFoundException) { return null; }
    }

    void Write(List<Account> next)
    {
        if (!Loaded) throw new InvalidDataException("账号文件未正确加载，已暂停修改。");
        Validate(next);
        byte[] data = JsonSerializer.SerializeToUtf8Bytes(next, Json);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllBytes(temp, data);
            var current = Read();
            if (current == null ? original != null : original == null || !original.SequenceEqual(current))
                throw new InvalidDataException("账号文件已被修改，请重启应用后再试。");
            File.Move(temp, path, overwrite: original != null);
            original = data;
            Items = next;
        }
        finally { File.Delete(temp); }
    }
}

public sealed record Profile(string Directory, string Name, string? Email)
{
    public override string ToString() => $"{Name}  ·  {Directory}" + (Email == null ? "" : $"  ·  {Email}");
}

public sealed class Profiles(string root)
{
    public static bool ValidDirectory(string? value) => value != null && value.Length <= 32
        && Regex.IsMatch(value, @"\A(Default|Profile [0-9]+)\z", RegexOptions.CultureInvariant);

    public bool Exists(string directory)
    {
        if (!ValidDirectory(directory)) return false;
        try
        {
            string folder = Path.Combine(root, directory);
            string preferences = Path.Combine(folder, "Preferences");
            return Directory.Exists(folder) && File.Exists(preferences)
                && !File.GetAttributes(folder).HasFlag(FileAttributes.ReparsePoint)
                && !File.GetAttributes(preferences).HasFlag(FileAttributes.ReparsePoint);
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException) { return false; }
    }

    public IEnumerable<Profile> Discover()
    {
        using var stream = new FileStream(Path.Combine(root, "Local State"), FileMode.Open, FileAccess.Read,
            FileShare.ReadWrite | FileShare.Delete);
        using var json = JsonDocument.Parse(stream);
        var cache = json.RootElement.GetProperty("profile").GetProperty("info_cache");
        foreach (var group in cache.EnumerateObject().GroupBy(p => p.Name, StringComparer.OrdinalIgnoreCase))
        {
            if (group.Count() != 1 || !Exists(group.Key)) continue;
            var item = group.Single().Value;
            if (item.ValueKind != JsonValueKind.Object ||
                item.TryGetProperty("is_omitted_from_profile_list", out var omitted) && omitted.ValueKind != JsonValueKind.False ||
                item.TryGetProperty("is_ephemeral", out var ephemeral) && ephemeral.ValueKind != JsonValueKind.False) continue;
            string? Get(string key) => item.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String
                && v.GetString()?.Trim() is { Length: > 0 } s && !s.Any(char.IsControl) ? s : null;
            string? email = Get("user_name");
            yield return new Profile(group.Key, Get("name") ?? group.Key, Account.ValidEmail(email) ? email : null);
        }
    }
}
