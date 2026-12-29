using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using System.Text.Json.Nodes;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.Storage;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Custos;

public sealed partial class MainWindow : Window
{
    private static readonly bool Smoke = Environment.GetCommandLineArgs().Contains("--custos-self-test");
    private static readonly string Library = Smoke ? Path.Combine(Path.GetTempPath(), "Custos-Test-" + Guid.NewGuid()) :
        Path.Combine(Core.Home, "Library");
    private readonly Core core = new(Library);
    private JsonObject catalog = new();
    private JsonObject[] Instances => catalog.Rows("instances");
    private JsonObject[] Games => catalog.Rows("games");
    private string selected = "";
    private new JsonObject? Current => Instances.FirstOrDefault(x => x.Text("id") == selected);
    private string page = "home";
    private bool loaded, working, closed, wide;
    private readonly HashSet<string> running = new();
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };

    public MainWindow()
    {
        InitializeComponent();
        SystemBackdrop = new MicaBackdrop();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        var ico = Path.Combine(Core.Assets, "Custos.ico");
        if (File.Exists(ico)) AppWindow.SetIcon(ico);
        AppLogo.Source = new BitmapImage(new Uri(Path.Combine(Core.Assets, "Custos.png")));
        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary);
        var area = display.WorkArea;
        double scale = Math.Max(1, GetDpiForWindow(WindowNative.GetWindowHandle(this)) / 96.0);
        int width = Math.Min(area.Width, (int)(1190 * scale));
        int height = Math.Min(area.Height, (int)(850 * scale));
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2,
            area.Y + (area.Height - height) / 2, width, height));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = Math.Min(width, (int)(620 * scale));
            presenter.PreferredMinimumHeight = Math.Min(height, (int)(560 * scale));
        }
        AppWindow.Closing += (_, e) =>
        {
            if (running.Count == 0) return;
            e.Cancel = true;
            Notify("仍有游戏运行，已保留启动器和 Steam 会话。");
            if (AppWindow.Presenter is OverlappedPresenter p) p.Minimize();
        };
        Closed += (_, _) => { closed = true; timer.Stop(); pageWork?.Cancel(); };
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    private async void LoadedShell(object sender, RoutedEventArgs e)
    {
        if (loaded) return;
        Nav.SelectedItem = HomeTab;
        loaded = true;
        if (Smoke) { await SelfTest(); return; }
        await Guard(async () =>
        {
            string path = Path.Combine(Core.Home, "selected.txt");
            if (File.Exists(path)) selected = (await File.ReadAllTextAsync(path)).Trim();
            await Reload();
        });
        timer.Tick += async (_, _) => await PollSteam();
        await RestoreSteam();
        timer.Start();
    }

    private void Navigate(NavigationView sender, NavigationViewSelectionChangedEventArgs e)
    {
        if (!loaded || e.SelectedItem is not NavigationViewItem item) return;
        page = (string)item.Tag;
        Message.IsOpen = false;
        Draw();
    }

    private void WindowResized(object sender, SizeChangedEventArgs e)
    {
        bool next = e.NewSize.Width >= 820;
        if (wide == next) return;
        wide = next;
        if (loaded && page is "home" or "games") Draw(false);
    }

    private void Draw(bool reset = true)
    {
        if (closed) return;
        bool mods = page == "mods";
        ModPanel.Visibility = mods ? Visibility.Visible : Visibility.Collapsed;
        Scroller.Visibility = mods ? Visibility.Collapsed : Visibility.Visible;
        if (reset) Scroller.ChangeView(null, 0, null, true);
        Body.Children.Clear();
        TitleText.Text = page switch
        {
            "games" => "游戏库", "mods" => "模组", "packs" => "整合包", "settings" => "设置与帮助", _ => "实例"
        };
        MainAction.Content = page switch
        {
            "games" => "导入游戏", "mods" => "导入模组", "packs" => "导入整合包", _ => "＋ 新建实例"
        };
        MainAction.Visibility = page == "settings" || (mods && Current is null) ? Visibility.Collapsed : Visibility.Visible;
        if (!mods) pageWork?.Cancel();
        switch (page)
        {
            case "games": DrawGames(); break;
            case "mods": DrawMods(); break;
            case "packs": DrawPacks(); break;
            case "settings": DrawSettings(); break;
            default: DrawHome(); break;
        }
    }

    private async Task Reload(string? id = null)
    {
        catalog = await core.Object("list");
        if (id != null) selected = id;
        if (Current is null) selected = Instances.FirstOrDefault()?.Text("id") ?? "";
        if (!Smoke) await File.WriteAllTextAsync(Path.Combine(Core.Home, "selected.txt"), selected);
        Draw(false);
    }

    private async Task SelectInstance(string id)
    {
        selected = id;
        modPage = 1;
        if (!Smoke) await File.WriteAllTextAsync(Path.Combine(Core.Home, "selected.txt"), selected);
        Draw(false);
    }

    private void Notify(string text, bool error = false)
    {
        if (closed) return;
        Message.Severity = error ? InfoBarSeverity.Error : InfoBarSeverity.Informational;
        Message.Message = text;
        Message.IsOpen = true;
    }

    private async Task Guard(Func<Task> action)
    {
        if (working || closed) return;
        working = true;
        Nav.IsEnabled = false;
        Message.IsOpen = false;
        ShowProgress();
        try { await action(); }
        catch (Exception ex) { Notify(ex.Message, true); }
        finally
        {
            working = false;
            if (!closed) { Nav.IsEnabled = true; ShowProgress(); }
        }
    }

    private void ShowProgress() => BusyBar.Visibility = working || reading || refreshing ?
        Visibility.Visible : Visibility.Collapsed;

    private async Task<bool> Confirm(string title, string explanation, string action)
    {
        var dialog = new ContentDialog { XamlRoot = Shell.XamlRoot, Title = title, Content = explanation,
            PrimaryButtonText = action, CloseButtonText = "取消", DefaultButton = ContentDialogButton.Close };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    private void ActionClick(object sender, RoutedEventArgs e)
    {
        if (page == "home") Nav.SelectedItem = GamesTab;
        else if (page == "mods")
        {
            var menu = new MenuFlyout();
            var zip = new MenuFlyoutItem { Text = "选择 ZIP" };
            zip.Click += async (_, _) => await Guard(() => Open("install"));
            var folder = new MenuFlyoutItem { Text = "选择模组文件夹" };
            folder.Click += async (_, _) => await Guard(() => Open("install", true));
            menu.Items.Add(zip);
            menu.Items.Add(folder);
            menu.ShowAt(MainAction);
        }
        else _ = Guard(() => Open(page == "packs" ? "import_bundle" : "import_game"));
    }

    private async Task Open(string operation, bool folder = false)
    {
        string? path;
        if (folder)
        {
            var picker = new FolderPicker();
            InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
            picker.FileTypeFilter.Add("*");
            path = (await picker.PickSingleFolderAsync())?.Path;
        }
        else
        {
            var picker = new FileOpenPicker();
            InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
            string[] types = operation switch
            {
                "install" => [".zip"], "import_game" => [".love", ".exe", ".zip"], _ => [".custospack", ".zip"]
            };
            foreach (var type in types) picker.FileTypeFilter.Add(type);
            path = (await picker.PickSingleFileAsync())?.Path;
        }
        if (path != null) await Import(operation, path);
    }

    private async Task Import(string operation, string path)
    {
        var item = await core.Object(operation, ("instance", selected), ("path", path), ("presets", Core.Presets()));
        if (operation == "import_bundle") { selected = item.Text("id"); Nav.SelectedItem = HomeTab; }
        await Reload();
        Notify("导入完成");
    }

    private async Task Export()
    {
        if (Current is null) return;
        var picker = new FileSavePicker();
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        picker.FileTypeChoices.Add("Custos 整合包", new List<string> { ".custospack" });
        picker.SuggestedFileName = string.Concat(Current.Text("name").Split(Path.GetInvalidFileNameChars()));
        var file = await picker.PickSaveFileAsync();
        if (file == null) return;
        var temporary = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".custospack");
        try
        {
            await core.Call("export_bundle", ("kind", "pack"), ("instance", selected), ("path", temporary));
            await Task.Run(() => File.Copy(temporary, file.Path, true));
            Notify("已导出 " + file.Name);
        }
        finally { File.Delete(temporary); }
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (!working && e.DataView.Contains(StandardDataFormats.StorageItems)) e.AcceptedOperation = DataPackageOperation.Copy;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (working || !e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        await Guard(async () =>
        {
            var files = await e.DataView.GetStorageItemsAsync();
            if (files.Count != 1) throw new IOException("请一次拖入一个游戏、模组或整合包。");
            var file = files[0];
            var op = file is StorageFolder ? "install" : Path.GetExtension(file.Path).ToLowerInvariant() switch
            {
                ".love" or ".exe" => "import_game", ".custospack" => "import_bundle",
                ".zip" => page == "games" ? "import_game" : "install",
                _ => throw new IOException("不支持此文件格式。")
            };
            if (op == "install" && Current == null) throw new IOException("请先在游戏库创建实例。");
            var target = op == "install" ? "实例「" + Current!.Text("name") + "」" : "游戏库";
            if (await Confirm("导入到" + target + "？", file.Name, "导入")) await Import(op, file.Path);
        });
    }

    private void PickFile(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        if (page == "mods" && Current is null) return;
        _ = Guard(() => Open(page switch { "mods" => "install", "packs" => "import_bundle", _ => "import_game" }));
    }

    private void FocusSearch(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        Nav.SelectedItem = ModsTab;
        Search.Focus(FocusState.Keyboard);
        Search.SelectAll();
    }

    private void RefreshPage(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        if (page == "mods" && online) _ = RefreshCatalog();
        else _ = Guard(() => Reload());
    }
}
