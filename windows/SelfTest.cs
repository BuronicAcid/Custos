using System.IO.Compression;
using System.Text.Json.Nodes;

namespace Custos;

public sealed partial class MainWindow
{
    // Explicitly opt in with --custos-self-test. Use a new temporary library
    // and never load the real account, selection, games, or network catalog.
    private async Task SelfTest()
    {
        var report = Path.Combine(Path.GetTempPath(), $"Custos-{Environment.ProcessId}.test");
        try
        {
            Directory.CreateDirectory(Library);
            var fixture = Path.Combine(Library, "fixture.zip");
            using (var zip = ZipFile.Open(fixture, ZipArchiveMode.Create))
            {
                using (var writer = new StreamWriter(zip.CreateEntry("main.lua").Open())) writer.Write("-- fixture");
                using (var writer = new StreamWriter(zip.CreateEntry("version.jkr").Open())) writer.Write("SYNTHETIC");
            }
            var game = await core.Object("import_game", ("path", fixture));
            var instance = await core.Object("create", ("game", game.Text("id")), ("name", "桌面测试 ★"),
                ("presets", Core.Presets()));
            await Reload(instance.Text("id"));
            if (Current?.Text("name") != "桌面测试 ★") throw new InvalidOperationException("UTF-8 bridge");
            steam = new JsonObject { ["phase"] = "signed_out" };
            Nav.SelectedItem = GamesTab;
            Nav.SelectedItem = PacksTab;
            Nav.SelectedItem = ModsTab;
            await ReadMods();
            if (page != "mods" || results.Number("total") != 2) throw new InvalidOperationException("Preset list");
            Search.Text = "Steamodded";
            await ReadMods();
            if (results.Number("total") != 1) throw new InvalidOperationException("Search");
            await core.Call("toggle", ("instance", selected), ("mod", "Steamodded"), ("enabled", false));
            await ReadMods();
            if (results.Rows("items")[0].Flag("enabled")) throw new InvalidOperationException("Toggle");
            Nav.SelectedItem = HomeTab;
            await core.Object("launch", ("instance", selected));
            await File.WriteAllTextAsync(report, "PASS WinUI navigation, Rust UTF-8, game, presets, search, toggle and launch plan");
        }
        catch (Exception ex)
        {
            await File.WriteAllTextAsync(report, "FAIL " + ex);
        }
        finally
        {
            pageWork?.Cancel();
            if (Directory.Exists(Library)) Directory.Delete(Library, true);
            Close();
        }
    }
}
