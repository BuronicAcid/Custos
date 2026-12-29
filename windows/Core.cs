using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Custos;

internal static class JsonFields
{
    public static string Text(this JsonObject o, string key) => o[key]?.ToString() ?? "";
    public static int Number(this JsonObject o, string key, int fallback = 0) => o[key]?.GetValue<int>() ?? fallback;
    public static bool Flag(this JsonObject o, string key, bool fallback = false) => o[key]?.GetValue<bool>() ?? fallback;
    public static JsonObject[] Rows(this JsonObject o, string key) =>
        (o[key] as JsonArray)?.OfType<JsonObject>().ToArray() ?? [];
    public static string Labels(this JsonObject o, string key) =>
        string.Join(" · ", (o[key] as JsonArray)?.Select(x => x?.ToString()) ?? []);
}

internal sealed class Core(string library)
{
    internal static readonly string Home = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Custos");
    internal static readonly string Assets = Path.Combine(AppContext.BaseDirectory, "Assets");
    internal static readonly string Runtime = Path.Combine(AppContext.BaseDirectory, "Runtime");
    internal static string Preset(string name) => Path.Combine(Assets, "Presets", name + ".zip");
    internal static JsonArray Presets() => new(Preset("CustosPlatform"), Preset("Steamodded"));

    [DllImport("custos_core.dll", CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    private static extern IntPtr custos_request(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string root, [MarshalAs(UnmanagedType.LPUTF8Str)] string query);
    [DllImport("custos_core.dll", CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    private static extern void custos_free(IntPtr value);

    public Task<JsonNode?> Call(string op, params (string key, JsonNode? value)[] fields) =>
        Task.Run(() =>
        {
            var body = new JsonObject { ["op"] = op };
            foreach (var (key, value) in fields) body[key] = value;
            var reply = custos_request(library, body.ToJsonString());
            if (reply == IntPtr.Zero) throw new IOException("无法读取本机游戏库。");
            try
            {
                var data = JsonNode.Parse(Marshal.PtrToStringUTF8(reply)!)!.AsObject();
                if (data["error"] is JsonNode error) throw new IOException(error.ToString());
                return data["value"];
            }
            finally { custos_free(reply); }
        });

    public async Task<JsonObject> Object(string op, params (string, JsonNode?)[] fields) =>
        (await Call(op, fields))?.AsObject() ?? throw new IOException("游戏库没有返回数据。");

    // Windows canonical paths from Rust may have the extended-length prefix.
    // PHYSFS and WinRT pickers expect standard DOS/UNC spelling.
    internal static string PathForHost(string path) =>
        path.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase) ? @"\\" + path[8..] :
        path.StartsWith(@"\\?\", StringComparison.Ordinal) ? path[4..] : path;
}

internal static class SteamVault
{
    private static readonly string FileName = Path.Combine(Core.Home, "Steam.bin");

    internal static string? Read()
    {
        if (!File.Exists(FileName)) return null;
        byte[] bytes = ProtectedData.Unprotect(File.ReadAllBytes(FileName), null, DataProtectionScope.CurrentUser);
        try { return Encoding.UTF8.GetString(bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    internal static void Save(string value)
    {
        Directory.CreateDirectory(Core.Home);
        var temporary = FileName + "." + Guid.NewGuid().ToString("N");
        byte[] bytes = Encoding.UTF8.GetBytes(value);
        try
        {
            File.WriteAllBytes(temporary, ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser));
            File.Move(temporary, FileName, true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
            File.Delete(temporary);
        }
    }

    internal static void Clear() => File.Delete(FileName);
}
