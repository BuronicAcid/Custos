using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using QRCoder;
using System.Diagnostics;
using System.Text.Json.Nodes;
using Windows.Storage.Streams;

namespace Custos;

public sealed partial class MainWindow
{
    private readonly SemaphoreSlim steamGate = new(1, 1);
    private JsonObject steam = new();
    private StackPanel? steamPanel;
    private bool polling;

    private async Task RestoreSteam()
    {
        try
        {
            string? credential = await Task.Run(SteamVault.Read);
            if (credential != null) await UpdateSteam("restore", credential);
            else await UpdateSteam("status");
        }
        catch { Notify("无法恢复 Steam 会话，请重新扫码。", true); }
    }

    private async Task PollSteam()
    {
        if (closed || polling || Smoke || steam.Text("phase") == "signed_out") return;
        polling = true;
        try { await UpdateSteam("status"); }
        catch { Notify("暂时无法读取 Steam 状态。", true); }
        finally { polling = false; }
    }

    private async Task UpdateSteam(string action, string? credential = null)
    {
        await steamGate.WaitAsync();
        try
        {
            var state = await core.Object("steam_" + action, ("credential", credential));
            if (state["credential"] is JsonNode secret)
            {
                state.Remove("credential");
                try { await Task.Run(() => SteamVault.Save(secret.GetValue<string>())); }
                catch { Notify("登录成功，但无法在这台电脑保存会话。", true); }
            }
            if (state.Text("phase") != "qr") state.Remove("qr");
            bool imported = state.Text("game") != "" && state.Text("game") != steam.Text("game");
            bool changed = !JsonNode.DeepEquals(steam, state);
            steam = state;
            if (action == "logout") await Task.Run(SteamVault.Clear);
            if (imported)
            {
                draftGame = state.Text("game");
                await Reload();
                Notify("游戏已加入本机游戏库");
            }
            else if (changed && page == "games") DrawSteam();
        }
        finally { steamGate.Release(); }
    }

    private void DrawSteam()
    {
        if (steamPanel == null || closed) return;
        var controls = steamPanel.Children;
        controls.Clear();
        controls.Add(Text("Steam", 20));
        string account = steam.Text("account");
        if (account.Length > 0) controls.Add(Text(account, 16));
        var phase = steam.Text("phase");
        switch (phase)
        {
            case "signed_out":
                controls.Add(Text("使用持有 Balatro 的 Steam 账号验证许可、下载游戏和同步在线游玩时长。", 14, true));
                controls.Add(ButtonFor("扫码登录 Steam", () => UpdateSteam("login"), true));
                break;
            case "qr":
                var value = steam.Text("qr");
                if (value.StartsWith("https://s.team/q/", StringComparison.Ordinal) && value.Length < 2048)
                {
                    var img = new Image { Width = 246, Height = 246 };
                    Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(img, "Steam 登录二维码");
                    controls.Add(img);
                    _ = ShowCode(img, value);
                }
                controls.Add(Text("用手机 Steam 令牌扫描自己刚发起的二维码，核对设备名称后确认。", 14, true));
                controls.Add(ButtonFor("取消登录", () => UpdateSteam("cancel")));
                break;
            case "ready":
                controls.Add(Text(steam.Flag("owned") ? "已验证 Balatro 许可" : "当前账号没有 Balatro 许可"));
                int minutes = steam.Number("minutes", -1);
                if (minutes >= 0) controls.Add(Text($"Steam 总时长    {minutes / 60} 小时 {minutes % 60} 分钟"));
                if (steam.Flag("blocked")) controls.Add(Text("其他设备正在游玩，已暂停同步。", 14, true));
                else if (steam.Flag("playing")) controls.Add(Text("正在同步在线游玩时长"));
                else if (steam.Flag("owned")) controls.Add(Text("从 Steam 下载并进入游戏后自动同步时长。", 14, true));
                if (steam.Flag("owned"))
                    controls.Add(ButtonFor("从 Steam 下载 Balatro", () => UpdateSteam("download"), true));
                controls.Add(ButtonFor("刷新许可和时长", () => UpdateSteam("refresh")));
                break;
            case "downloading":
                double progress = Math.Clamp(steam["progress"]?.GetValue<double>() ?? 0, 0, 1);
                controls.Add(Text($"正在下载并校验  {progress:P0}"));
                controls.Add(new ProgressBar { Maximum = 1, Value = progress });
                controls.Add(ButtonFor("取消下载", () => UpdateSteam("cancel")));
                break;
            case "error":
                controls.Add(ButtonFor("重新扫码", () => UpdateSteam("login"), true));
                if (account != "") controls.Add(ButtonFor("重新连接", () => UpdateSteam("refresh")));
                break;
            default:
                controls.Add(new ProgressBar { IsIndeterminate = true });
                controls.Add(Text(phase switch
                {
                    "checking" => "正在验证 Balatro 许可…", "reconnecting" => "正在重新连接…", _ => "正在连接 Steam…"
                }));
                if (phase == "connecting") controls.Add(ButtonFor("取消登录", () => UpdateSteam("cancel")));
                break;
        }
        if (steam.Text("error") != "") controls.Add(Text(steam.Text("error")));
        if (account != "") controls.Add(ButtonFor("退出登录", async () =>
        {
            if (await Confirm("退出 Steam？", "清除本机保存的登录信息，已下载的游戏和存档会保留。", "退出"))
                await UpdateSteam("logout");
        }));
    }

    private async Task ShowCode(Image target, string value)
    {
        try
        {
            var png = await Task.Run(() => PngByteQRCodeHelper.GetQRCode(value, QRCodeGenerator.ECCLevel.M, 12));
            var image = await LoadImage(png, 0);
            if (!closed && steam.Text("qr") == value) target.Source = image;
        }
        catch { Notify("无法显示 Steam 登录二维码，请重试。", true); }
    }

    private static async Task<BitmapImage> LoadImage(byte[] data, int width)
    {
        using var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream))
        {
            writer.WriteBytes(data);
            await writer.StoreAsync();
            await writer.FlushAsync();
            writer.DetachStream();
        }
        stream.Seek(0);
        var bitmap = new BitmapImage();
        if (width > 0) bitmap.DecodePixelWidth = width;
        await bitmap.SetSourceAsync(stream);
        return bitmap;
    }

    private async Task StartGame(string id)
    {
        if (running.Contains(id)) return;
        var plan = await core.Object("launch", ("instance", id), ("platformPreset", Core.Preset("CustosPlatform")));
        string runtime = Core.Runtime;
        var start = new ProcessStartInfo(Path.Combine(runtime, "love.exe"))
        {
            WorkingDirectory = runtime,
            UseShellExecute = false
        };
        string log = Core.PathForHost(plan.Text("log"));
        string marker = Path.Combine(Path.GetDirectoryName(log)!, "running");
        start.ArgumentList.Add(Path.Combine(Core.Assets, "custos.love"));
        start.Environment["LOVELY_MOD_DIR"] = Core.PathForHost(plan.Text("mods"));
        start.Environment["CUSTOS_GAME"] = Core.PathForHost(plan.Text("game"));
        start.Environment["CUSTOS_SAVE"] = Core.PathForHost(plan.Text("save"));
        start.Environment["CUSTOS_RUN_LOG"] = log;
        start.Environment["CUSTOS_INSTANCE"] = id;
        start.Environment["CUSTOS_RUNNING"] = marker;
        // These are siblings of love.exe. Pass only ASCII module names to
        // LuaJIT, which uses the Windows ANSI loader for package.loadlib.
        start.Environment["CUSTOS_LOVELY"] = "custos_lovely.dll";
        start.Environment["CUSTOS_LUA"] = Path.Combine(runtime, "lua51.dll");
        start.Environment["CUSTOS_PHYSFS"] = "love.dll";
        var child = Process.Start(start) ?? throw new IOException("无法启动 LÖVE。");
        running.Add(id);
        Draw(false);
        _ = TrackGame(child, id, plan["instance"]!["game"]!.GetValue<string>(), marker);
    }

    private async Task TrackGame(Process process, string id, string game, string marker)
    {
        bool playing = false, started = false;
        try
        {
            Task exit = process.WaitForExitAsync();
            while (!exit.IsCompleted)
            {
                var age = DateTime.UtcNow - File.GetLastWriteTimeUtc(marker);
                bool active = File.Exists(marker) && age.TotalSeconds is >= 0 and < 6.5;
                started |= active;
                if (active != playing)
                {
                    await core.Call("steam_play", ("id", id), ("game", game), ("pid", process.Id), ("active", active));
                    playing = active;
                }
                await Task.WhenAny(exit, Task.Delay(450));
            }
            await exit;
            if (!started || process.ExitCode != 0) Notify("游戏没有正常结束，可在实例中查看运行日志。", true);
        }
        catch (Exception ex) { Notify("游戏进程状态不可用。" + ex.Message, true); }
        finally
        {
            process.Dispose();
            try { await core.Call("steam_play", ("id", id), ("active", false)); }
            catch { Notify("无法更新 Steam 游玩状态。", true); }
            running.Remove(id);
            if (page == "home") Draw(false);
        }
    }
}
