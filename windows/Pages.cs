using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using System.Diagnostics;
using System.Text.Json.Nodes;
using Windows.System;

namespace Custos;

public sealed partial class MainWindow
{
    private static Brush Brush(string name) => (Brush)Application.Current.Resources[name];
    private static TextBlock Text(string text, double size = 14, bool muted = false)
    {
        var block = new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap };
        if (size > 16) block.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        if (muted) block.Foreground = Brush("TextFillColorSecondaryBrush");
        return block;
    }

    private static StackPanel Column(params UIElement[] items)
    {
        var box = new StackPanel { Spacing = 12 };
        foreach (var item in items) box.Children.Add(item);
        return box;
    }

    private static Border Card(params UIElement[] items) => new()
    {
        Background = Brush("CardBackgroundFillColorDefaultBrush"),
        BorderBrush = Brush("CardStrokeColorDefaultBrush"),
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(12),
        Padding = new Thickness(22),
        Child = Column(items)
    };

    private static StackPanel Row(params UIElement[] items)
    {
        var row = Column(items);
        row.Orientation = Orientation.Horizontal;
        return row;
    }

    private void Pair(FrameworkElement first, FrameworkElement second, double ratio = 1)
    {
        if (!wide) { Body.Children.Add(first); Body.Children.Add(second); return; }
        var grid = new Grid { ColumnSpacing = 16 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(ratio, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(first);
        Grid.SetColumn(second, 1);
        grid.Children.Add(second);
        Body.Children.Add(grid);
    }
    private Button ButtonFor(string title, Func<Task> work, bool accent = false)
    {
        var button = new Button { Content = title, MinHeight = 36, Padding = new Thickness(16, 7, 16, 7) };
        if (accent) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        button.Click += async (_, _) => await Guard(work);
        return button;
    }

    private ComboBox InstancePicker()
    {
        var items = Instances;
        var picker = new ComboBox { Header = "当前实例", ItemsSource = items.Select(i => i.Text("name")).ToArray(),
            SelectedIndex = Array.FindIndex(items, i => i.Text("id") == selected), HorizontalAlignment = HorizontalAlignment.Stretch };
        picker.SelectionChanged += async (_, _) =>
        {
            if (picker.SelectedIndex >= 0) await Guard(() => SelectInstance(items[picker.SelectedIndex].Text("id")));
        };
        return picker;
    }

    private void DrawHome()
    {
        if (Current is not { } item)
        {
            Body.Children.Add(Card(Text("创建第一个实例", 22),
                Text("每个实例有独立的存档、模组和运行日志。请先下载或导入自己持有的游戏文件。", 14, true),
                ButtonFor("打开游戏库", () => { Nav.SelectedItem = GamesTab; return Task.CompletedTask; }, true)));
            return;
        }
        string id = selected;
        string version = Games.FirstOrDefault(x => x.Text("id") == item.Text("game"))?.Text("version") ?? "";
        var mods = item["mods"]!.AsObject();
        int count = mods.Count(x => x.Value!.AsObject().Flag("enabled"));
        var play = ButtonFor(running.Contains(id) ? "游戏运行中" : "▶  开始游戏", () => StartGame(id), true);
        play.IsEnabled = !running.Contains(id);
        play.HorizontalAlignment = HorizontalAlignment.Stretch;
        play.MinHeight = 48;
        var hero = new Border
        {
            CornerRadius = new CornerRadius(12), Padding = new Thickness(24),
            Background = new LinearGradientBrush
            {
                EndPoint = new Windows.Foundation.Point(1, 1),
                GradientStops = { new GradientStop { Color = ColorHelper.FromArgb(255, 40, 57, 139), Offset = 0 },
                    new GradientStop { Color = ColorHelper.FromArgb(255, 83, 101, 216), Offset = 1 } }
            }
        };
        var title = Text(item.Text("name"), 26);
        var label = Text($"BALATRO   ·   {version}", 13);
        var details = Text($"已启用 {count} 个模组    /    共 {mods.Count} 个");
        foreach (var element in new[] { title, label, details }) element.Foreground = new SolidColorBrush(Colors.White);
        hero.Child = Column(label, title, details);
        var manage = Card(Text("实例管理", 19),
            Row(ButtonFor("重命名", () => EditName(item, false)), ButtonFor("复制实例", () => EditName(item, true))),
            ButtonFor("导入存档文件夹", () => Open("import_slot", true)),
            Text("选择含有 profile.jkr 的 1、2 或 3 号文件夹，目标档位须为空。", 13, true),
            ButtonFor("打开存档位置", () => ShowFolder(Path.Combine(Library, "instances", id, "save"))),
            ButtonFor("查看运行日志", () => Logs(id)),
            ButtonFor("删除实例…", async () =>
            {
                if (await Confirm("删除「" + item.Text("name") + "」？", "该实例的存档和运行记录将一起删除。", "删除"))
                {
                    await core.Call("delete", ("instance", id));
                    await Reload();
                }
            }));
        var primary = Column(hero, Card(InstancePicker(), play,
            ButtonFor("管理模组", () => { Nav.SelectedItem = ModsTab; return Task.CompletedTask; })));
        Pair(primary, manage, 1.2);
    }

    private static async Task ShowFolder(string path) =>
        _ = await Launcher.LaunchFolderAsync(await Windows.Storage.StorageFolder.GetFolderFromPathAsync(path));

    private async Task EditName(JsonObject instance, bool clone)
    {
        var input = new TextBox { Header = "实例名称", MaxLength = 80, Text = instance.Text("name") + (clone ? " 副本" : "") };
        var dialog = new ContentDialog { XamlRoot = Shell.XamlRoot, Title = clone ? "复制实例" : "重命名",
            Content = input, PrimaryButtonText = "保存", CloseButtonText = "取消", DefaultButton = ContentDialogButton.Primary };
        input.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = input.Text.Trim().Length > 0;
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        var value = await core.Object(clone ? "clone" : "rename", ("instance", selected), ("name", input.Text.Trim()));
        await Reload(value.Text("id"));
    }
    private async Task Logs(string id)
    {
        var log = (await core.Call("logs", ("instance", id)))?.ToString();
        var text = Text(string.IsNullOrEmpty(log) ? "还没有运行记录。" : log, 12);
        text.IsTextSelectionEnabled = true;
        text.FontFamily = new FontFamily("Consolas");
        var dialog = new ContentDialog { XamlRoot = Shell.XamlRoot, Title = "运行日志",
            Content = new ScrollViewer { Content = text, MaxHeight = 480 }, CloseButtonText = "关闭" };
        await dialog.ShowAsync();
    }

    private string draftName = "", draftGame = "";
    private void DrawGames()
    {
        steamPanel = Column();
        DrawSteam();
        var games = Games;
        var panel = Column(Text("本机游戏", 19), Text("可以直接拖入 Balatro.exe 或 Balatro.love。", 14, true));
        if (games.Length > 0)
        {
            var picker = new ComboBox
            {
                Header = "游戏版本", HorizontalAlignment = HorizontalAlignment.Stretch,
                ItemsSource = games.Select(x => "Balatro " + x.Text("version") + "  ·  " + x.Text("id")[..10]).ToArray(),
                SelectedIndex = Math.Max(0, Array.FindIndex(games, x => x.Text("id") == draftGame))
            };
            picker.SelectionChanged += (_, _) => { if (picker.SelectedIndex >= 0) draftGame = games[picker.SelectedIndex].Text("id"); };
            var name = new TextBox { Header = "新实例名称", PlaceholderText = "例如 日常游玩", MaxLength = 80, Text = draftName };
            var create = ButtonFor("创建实例", async () =>
            {
                var record = await core.Object("create", ("game", games[picker.SelectedIndex].Text("id")),
                    ("name", name.Text.Trim()), ("presets", Core.Presets()));
                draftName = "";
                await Reload(record.Text("id"));
                Nav.SelectedItem = HomeTab;
            }, true);
            create.IsEnabled = name.Text.Trim().Length > 0;
            name.TextChanged += (_, _) => { draftName = name.Text; create.IsEnabled = draftName.Trim().Length > 0; };
            panel.Children.Add(picker);
            panel.Children.Add(name);
            panel.Children.Add(create);
        }
        else panel.Children.Add(Text("从 Steam 下载或导入游戏后，即可创建独立实例。"));
        Pair(Card(steamPanel), Card(panel));
    }

    private void DrawPacks()
    {
        Body.Children.Add(Card(Text("从整合包创建实例", 19),
            Text("选择 .custospack 导入其中的模组和启用状态。请先在游戏库准备相同版本的游戏。", 14, true),
            ButtonFor("选择整合包", () => Open("import_bundle"))));
        if (Current == null) return;
        Body.Children.Add(Card(Text("分享与替换", 19), InstancePicker(),
            Text("导出内容只包含模组和实例配置。游戏、存档与平台适配组件保留在本机。", 14, true),
            Row(ButtonFor("导出整合包", Export, true), ButtonFor("替换实例模组…", async () =>
            {
                if (await Confirm("替换「" + Current?.Text("name") + "」中的模组？", "保留存档，将普通模组和启用状态替换为整合包的内容。", "选择文件"))
                    await Open("apply_pack");
            }))));
    }
    private void DrawSettings()
    {
        Body.Children.Add(Card(Text("本机存储", 19), Text(Library, 13, true),
            Row(ButtonFor("打开游戏库文件夹", () => ShowFolder(Library)), ButtonFor("清理未使用的缓存…", async () =>
            {
                if (!await Confirm("清理缓存？", "移除所有实例都不再引用的模组和旧的启动缓存。", "清理")) return;
                var n = await core.Call("clean_cache");
                Notify($"已清理 {n} 项缓存");
            }))));
        Body.Children.Add(Card(Text("快捷键与拖放", 19),
            Text("Ctrl+F    搜索模组\nCtrl+O    从当前页面导入文件\nF5           刷新页面或在线目录", 14, true),
            Text("也可以直接拖入游戏、模组 ZIP、模组文件夹或整合包。在游戏库拖入 ZIP 会按游戏文件处理。")));
        Body.Children.Add(Card(Text("Custos 0.5.0", 19), Text("Windows x64 · WinUI 3", 14, true),
            ButtonFor("第三方组件与许可", () => ShowFolder(Path.Combine(Core.Assets, "Notices")))));
    }
}
