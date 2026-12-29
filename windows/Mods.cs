using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using System.ComponentModel;
using System.Text.Json.Nodes;
using Windows.System;

namespace Custos;

public sealed class ModTile : INotifyPropertyChanged
{
    internal JsonObject Item { get; }
    public bool Online { get; }
    public bool Enabled => Item.Flag("enabled");
    public bool Installed => Item["enabled"] != null;
    public Visibility SwitchVisibility => Online ? Visibility.Collapsed : Visibility.Visible;
    public string Name => Item.Text("name");
    public string Release => Item.Text("version") == "HEAD" ? "默认分支" : Item.Text("version");
    public string Subtitle => string.Join(" · ", new[] { Item.Text("author"), Release }.Where(s => s.Length > 0));
    public string Provider => Item.Text("source") switch
    {
        "bmi" => "BMI", "thunderstore" => "Thunderstore", "ledger" => "Mod Ledger", _ => "本机"
    };
    public string Caption => Provider + (Installed ? (Enabled ? "  ·  已启用" : "  ·  已停用") :
        Item["categories"] is JsonArray { Count: > 0 } a ? "  ·  " + a[0] : "");
    public string Initials => new string(Name.Where(char.IsLetterOrDigit).Take(2).ToArray()).ToUpperInvariant();
    public SolidColorBrush Color { get; }
    public BitmapImage? Photo { get; private set; }
    public event PropertyChangedEventHandler? PropertyChanged;
    internal ModTile(JsonObject item, bool online)
    {
        Item = item;
        Online = online;
        string[] palette = ["4253AB", "6357A7", "087776", "A73752", "22669C", "82429F"];
        string tint = palette[Name.Sum(c => c) % palette.Length];
        var bytes = Convert.FromHexString(tint);
        Color = new SolidColorBrush(ColorHelper.FromArgb(255, bytes[0], bytes[1], bytes[2]));
    }
    internal void SetPhoto(BitmapImage image)
    {
        Photo = image;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Photo)));
    }
}

public sealed partial class MainWindow
{
    private bool online, reading, refreshing, settingControls;
    private string provider = "all", filter = "all", requestedQuery = "";
    private int modPage = 1;
    private JsonObject results = new();
    private CancellationTokenSource? pageWork;
    private readonly HashSet<string> attempted = new();
    private readonly SemaphoreSlim downloads = new(4);
    private readonly Dictionary<string, BitmapImage> images = new();
    private static readonly string[] Providers = ["all", "bmi", "thunderstore", "ledger"];
    private static readonly string[] Filters = ["all", "enabled", "disabled"];

    private void DrawMods()
    {
        settingControls = true;
        var instances = Instances;
        ModInstance.ItemsSource = instances.Select(i => i.Text("name")).ToArray();
        ModInstance.SelectedIndex = Array.FindIndex(instances, i => i.Text("id") == selected);
        ModInstance.IsEnabled = instances.Length > 0;
        if (online)
        {
            Source.ItemsSource = new[] { "全部来源", "Balatro Mod Index", "Thunderstore", "Mod Ledger" };
            Source.SelectedIndex = Array.IndexOf(Providers, provider);
        }
        else
        {
            Source.ItemsSource = new[] { "全部模组", "已启用", "已停用" };
            Source.SelectedIndex = Array.IndexOf(Filters, filter);
        }
        ReloadButton.Visibility = online ? Visibility.Visible : Visibility.Collapsed;
        settingControls = false;
        _ = ReadMods();
    }

    private async Task ReadMods(bool debounce = false)
    {
        pageWork?.Cancel();
        var current = new CancellationTokenSource();
        pageWork = current;
        var token = current.Token;
        var query = requestedQuery = Search.Text.Trim();
        reading = true;
        ShowProgress();
        Tiles.IsEnabled = false;
        Previous.IsEnabled = Next.IsEnabled = PageNumber.IsEnabled = false;
        try
        {
            if (debounce) await Task.Delay(180, token);
            var result = await core.Object("catalog_page", ("online", online), ("query", query),
                ("source", online ? provider : "all"), ("filter", online ? "all" : filter),
                ("instance", selected), ("page", modPage), ("perPage", 20));
            token.ThrowIfCancellationRequested();
            results = result;
            int pages = result.Number("pages", 1);
            modPage = result.Number("page", 1);
            var tiles = result.Rows("items").Select(x => new ModTile(x, online)).ToArray();
            ModSummary.Text = $"已启用 {result.Number("enabledCount")} / 已安装 {result.Number("installedCount")}   ·   共 {result.Number("total")} 项";
            settingControls = true;
            Tiles.ItemsSource = tiles;
            if (tiles.Length > 0) Tiles.ScrollIntoView(tiles[0], ScrollIntoViewAlignment.Leading);
            EmptyMods.Text = tiles.Length > 0 ? "" : online && refreshing ? "正在载入目录…" :
                Search.Text.Length > 0 ? "没有符合条件的模组" : online ? "暂无可用目录，请刷新" : "还没有模组，可以先浏览在线目录";
            Pager.Visibility = pages > 1 ? Visibility.Visible : Visibility.Collapsed;
            PageNumber.ItemsSource = Enumerable.Range(1, pages).Select(n => $"{n} / {pages}").ToArray();
            PageNumber.SelectedIndex = modPage - 1;
            settingControls = false;
            ResizeTiles();
            foreach (var tile in tiles) _ = LoadIcon(tile, token);
            if (online && !refreshing)
            {
                var missing = result.Rows("sources").Where(s => s.Flag("stale") && !attempted.Contains(s.Text("id"))).ToArray();
                if (missing.Length > 0) _ = RefreshCatalog(missing);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { if (!token.IsCancellationRequested) Notify(ex.Message, true); }
        finally
        {
            if (pageWork == current)
            {
                settingControls = false;
                reading = false;
                Tiles.IsEnabled = true;
                PageNumber.IsEnabled = true;
                Previous.IsEnabled = modPage > 1;
                Next.IsEnabled = modPage < results.Number("pages", 1);
                ShowProgress();
            }
        }
    }

    private async Task RefreshCatalog(JsonObject[]? requested = null)
    {
        if (refreshing || Smoke) return;
        var sources = requested ?? results.Rows("sources");
        refreshing = true;
        ShowProgress();
        ReloadButton.IsEnabled = false;
        var failures = new List<string>();
        try
        {
            await Task.WhenAll(sources.Select(async item =>
            {
                attempted.Add(item.Text("id"));
                try
                {
                    await core.Call("catalog_refresh", ("source", item.Text("id")));
                    if (page == "mods" && !closed) await ReadMods();
                }
                catch { failures.Add(item.Text("name")); }
            }));
            if (failures.Count > 0) Notify(string.Join("、", failures) + " 刷新失败，已保留可用的目录。", true);
        }
        finally
        {
            refreshing = false;
            if (!closed)
            {
                ReloadButton.IsEnabled = true;
                ShowProgress();
                if (page == "mods" && results.Number("total") == 0) await ReadMods();
            }
        }
    }

    private async Task LoadIcon(ModTile tile, CancellationToken token)
    {
        string local = tile.Item.Text("localIcon"), url = tile.Item.Text("icon");
        if (local == "" && tile.Item.Text("modId") == "CustosPlatform")
            local = Path.Combine(Core.Assets, "Custos.png");
        if (local == "" && url == "") return;
        string key = local + "\n" + url;
        if (images.TryGetValue(key, out var known)) { tile.SetPhoto(known); return; }
        try
        {
            await downloads.WaitAsync(token);
            try
            {
                var path = Core.PathForHost(local);
                if (!File.Exists(path) && url != "")
                    path = Core.PathForHost((await core.Call("catalog_icon", ("url", url)))?.ToString() ?? "");
                if (path == "" || !File.Exists(path)) return;
                token.ThrowIfCancellationRequested();
                var data = await File.ReadAllBytesAsync(path, token);
                var bitmap = await LoadImage(data, 192);
                token.ThrowIfCancellationRequested();
                if (images.Count >= 96) images.Remove(images.Keys.First());
                images[key] = bitmap;
                tile.SetPhoto(bitmap);
            }
            finally { downloads.Release(); }
        }
        catch (Exception) { /* No usable image. Keep the accessible monogram. */ }
    }

    private async void SelectModInstance(object sender, SelectionChangedEventArgs e)
    {
        if (!loaded || settingControls || ModInstance.SelectedIndex < 0) return;
        var instances = Instances;
        if (ModInstance.SelectedIndex < instances.Length && instances[ModInstance.SelectedIndex].Text("id") != selected)
            await Guard(() => SelectInstance(instances[ModInstance.SelectedIndex].Text("id")));
    }

    private void ScopeChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (!loaded || settingControls || online == (sender.SelectedItem == Online)) return;
        online = sender.SelectedItem == Online;
        settingControls = true;
        Search.Text = "";
        modPage = 1;
        DrawMods();
    }
    private void SearchChanged(object sender, TextChangedEventArgs e)
    {
        // WinUI can dispatch TextChanged for a programmatic reset after the
        // first page has arrived. A delayed echo must not undo a page jump.
        if (!loaded || settingControls || Search.Text.Trim() == requestedQuery) return;
        modPage = 1;
        _ = ReadMods(Search.Text.Length > 0);
    }
    private void FilterChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!loaded || settingControls || Source.SelectedIndex < 0) return;
        if (online ? provider == Providers[Source.SelectedIndex] : filter == Filters[Source.SelectedIndex]) return;
        if (online) provider = Providers[Source.SelectedIndex];
        else filter = Filters[Source.SelectedIndex];
        modPage = 1;
        _ = ReadMods();
    }
    private void RefreshSources(object sender, RoutedEventArgs e) => _ = RefreshCatalog();
    private void GoPrevious(object sender, RoutedEventArgs e) { if (modPage > 1) { modPage--; _ = ReadMods(); } }
    private void GoNext(object sender, RoutedEventArgs e) { modPage++; _ = ReadMods(); }
    private void GoPage(object sender, SelectionChangedEventArgs e)
    {
        if (!loaded || settingControls || PageNumber.SelectedIndex < 0 || PageNumber.SelectedIndex + 1 == modPage) return;
        modPage = PageNumber.SelectedIndex + 1;
        _ = ReadMods();
    }
    private void TileAreaResized(object sender, SizeChangedEventArgs e) => ResizeTiles();
    private void ResizeTiles()
    {
        if (Tiles.ItemsPanelRoot is not ItemsWrapGrid grid || Tiles.ActualWidth < 100) return;
        double available = Tiles.ActualWidth - 18;
        grid.ItemWidth = Math.Floor(available / Math.Max(1, Math.Floor(available / 320)));
    }

    private async void ToggleMod(object sender, RoutedEventArgs args)
    {
        if (settingControls || reading || working || online || sender is not ToggleSwitch control ||
            control.DataContext is not ModTile tile || !control.IsLoaded || control.IsOn == tile.Enabled) return;
        var next = control.IsOn;
        await Guard(async () =>
        {
            try { await ChangeMod(tile, "toggle", next); }
            catch { control.IsOn = tile.Enabled; throw; }
        });
    }
    private async Task ChangeMod(ModTile tile, string op, bool enabled = false)
    {
        var item = tile.Item;
        await core.Call(op, ("instance", selected), ("mod", item.Text("modId")), ("enabled", enabled),
            ("key", item.Text("key")), ("version", item.Text("version")), ("replace", item.Text("digest")));
        await Reload();
        Notify(tile.Name + (op == "remove_mod" ? " 已移除" : op == "catalog_install" ? " 已安装" : enabled ? " 已启用" : " 已停用"));
    }

    private async void OpenDetails(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is not ModTile tile || working) return;
        try { await Details(tile); }
        catch (Exception ex) { Notify(ex.Message, true); }
    }
    private async Task Details(ModTile tile)
    {
        var item = tile.Item;
        var icon = new Grid { Width = 84, Height = 84, CornerRadius = new CornerRadius(16), Background = tile.Color };
        if (tile.Photo != null) icon.Children.Add(new Image { Source = tile.Photo, Stretch = Stretch.UniformToFill });
        else icon.Children.Add(new TextBlock { Text = tile.Initials, FontSize = 24, Foreground = new SolidColorBrush(Colors.White),
            VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center });
        var content = Column(Row(icon, Column(Text(tile.Provider, 17), Text(tile.Release))),
            Text(item.Text("author"), 14, true));
        if (item.Text("description") != "") content.Children.Add(Text(item.Text("description")));
        foreach (var (key, value) in new[] { ("模组 ID", item.Text("modId")), ("已安装", tile.Online ? item.Text("installedVersion") : ""),
                ("类别", item.Labels("categories")), ("依赖", item.Labels("dependencies")), ("更新", item.Text("updated")),
                ("下载量", item.Text("downloads")) })
            if (value != "") content.Children.Add(Text($"{key}     {value}", 13, true));
        if (Uri.TryCreate(item.Text("link"), UriKind.Absolute, out var uri) && uri.Scheme == "https" &&
            uri.Host is "github.com" or "thunderstore.io")
            content.Children.Add(new HyperlinkButton { Content = "打开项目主页", NavigateUri = uri });
        if (tile.Online) content.Children.Add(Text(Current == null ? "请先在游戏库创建实例。" :
            item.Text("source") == "ledger" ? "安装项目默认分支，可能包含开发中的改动。依赖需另行安装。" :
            "请只安装你信任的模组，依赖需另行安装。", 13, true));
        var target = Current?.Text("name") ?? "";
        var dialog = new ContentDialog { XamlRoot = Shell.XamlRoot, Title = tile.Name,
            Content = new ScrollViewer { Content = content, MaxHeight = 440 },
            PrimaryButtonText = Current == null ? "" : tile.Online ? tile.Installed ? "替换版本" : "安装" : tile.Enabled ? "停用" : "启用",
            SecondaryButtonText = tile.Online ? "" : "移除", CloseButtonText = "关闭" };
        if (Current != null) content.Children.Add(Text("目标实例    " + target));
        var result = await dialog.ShowAsync();
        if (result == ContentDialogResult.Primary)
        {
            if (tile.Online && tile.Installed && !await Confirm("替换已安装版本？", $"将替换「{target}」中的 {tile.Name}。", "替换")) return;
            await Guard(() => ChangeMod(tile, tile.Online ? "catalog_install" : "toggle", !tile.Enabled));
        }
        else if (result == ContentDialogResult.Secondary && await Confirm("移除模组？", $"从「{target}」移除 {tile.Name}。", "移除"))
            await Guard(() => ChangeMod(tile, "remove_mod"));
    }
}
