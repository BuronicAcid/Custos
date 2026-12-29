using System.IO.Compression;
using System.Text.Json.Nodes;

namespace Custos;

public sealed partial class MainWindow
{
    // Explicitly opt in with --custos-self-test. Use a new temporary library
    // and never load the real account, selection, games, or user catalog.
    private async Task SelfTest()
    {
        async Task ReadTestMods()
        {
            // Drain queued TextChanged and SelectionChanged events before the next assertion.
            Task DrainEvents()
            {
                var ready = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                if (!DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => ready.SetResult()))
                    throw new InvalidOperationException("UI dispatcher closed");
                return ready.Task;
            }
            await DrainEvents();
            await ReadMods();
            do
            {
                while (reading) await Task.Delay(10);
                await DrainEvents();
            } while (reading);
        }

        var report = Path.Combine(Path.GetTempPath(), $"Custos-{Environment.ProcessId}.test");
        try
        {
            Directory.CreateDirectory(Library);
            var snapshots = Directory.CreateDirectory(Path.Combine(Library, "catalog"));
            var items = new JsonArray();
            for (int i = 1; i <= 43; i++)
                items.Add(new JsonObject { ["key"] = $"bmi:demo-{i}", ["source"] = "bmi", ["name"] = $"Card {i:00}" });
            var snapshot = new JsonObject { ["time"] = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), ["entries"] = items };
            await File.WriteAllTextAsync(Path.Combine(snapshots.FullName, "bmi.json"), snapshot.ToJsonString());
            var fixture = Path.Combine(Library, "fixture.zip");
            using (var zip = ZipFile.Open(fixture, ZipArchiveMode.Create))
            {
                using (var writer = new StreamWriter(zip.CreateEntry("conf.lua").Open()))
                    writer.Write("function love.conf(t) t.window = false; t.modules.audio = false; " +
                                 "t.modules.graphics = false; t.modules.window = false end");
                using (var writer = new StreamWriter(zip.CreateEntry("main.lua").Open()))
                    writer.Write("""
                        local fs, name = love.filesystem, "test.txt"
                        local value = fs.getInfo(name) and tonumber((fs.read(name))) or 0
                        assert(fs.write(name, tostring(value + 1)))
                        function love.run()
                            local stop = love.timer.getTime() + 1
                            return function()
                                love.timer.sleep(.01)
                                if love.timer.getTime() > stop then return 0 end
                            end
                        end
                        """);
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
            await ReadTestMods();
            if (page != "mods" || results.Number("total") != 2) throw new InvalidOperationException("Preset list");
            Search.Text = "Steamodded";
            await ReadTestMods();
            if (results.Number("total") != 1) throw new InvalidOperationException("Search");
            await core.Call("toggle", ("instance", selected), ("mod", "Steamodded"), ("enabled", false));
            await ReadTestMods();
            if (results.Rows("items")[0].Flag("enabled")) throw new InvalidOperationException("Toggle");
            Scope.SelectedItem = Online;
            await ReadTestMods();
            if (!online || modPage != 1 || results.Number("pages") != 3 || results.Rows("items").Length != 20)
                throw new InvalidOperationException("First page");
            PageNumber.SelectedIndex = 2;
            await ReadTestMods();
            if (modPage != 3 || results.Rows("items").Length != 3 || Next.IsEnabled || !Previous.IsEnabled)
                throw new InvalidOperationException("Last page");
            Search.Text = "Card 23";
            await ReadTestMods();
            if (modPage != 1 || results.Rows("items").Single().Text("name") != "Card 23")
                throw new InvalidOperationException("Cross-page search");
            Nav.SelectedItem = HomeTab;
            for (int count = 1; count <= 2; count++)
            {
                await StartGame(selected);
                while (running.Contains(selected)) await Task.Delay(50);
                var save = Path.Combine(Library, "instances", selected, "save", "test.txt");
                if (await File.ReadAllTextAsync(save) != count.ToString())
                    throw new InvalidOperationException("Could not resume isolated save");
            }
            await File.WriteAllTextAsync(report, "PASS WinUI navigation, Rust UTF-8, presets, search, paging, toggle and LÖVE relaunch");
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
