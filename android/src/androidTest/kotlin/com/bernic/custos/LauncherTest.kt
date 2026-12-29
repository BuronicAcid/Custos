package com.bernic.custos

import android.app.ActivityManager
import android.content.Intent
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*

/** Only synthetic content, in a new library owned by the debug application. */
class LauncherTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private lateinit var core: Core
    private lateinit var base: File
    private lateinit var id: String

    private fun fixture(name: String, vararg contents: Pair<String, String>): String {
        val file = File(base, name)
        ZipOutputStream(file.outputStream()).use { zip ->
            contents.forEach { (path, value) ->
                zip.putNextEntry(ZipEntry(path))
                zip.write(value.toByteArray())
                zip.closeEntry()
            }
        }
        return file.path
    }

    @Before fun prepare() {
        val app = compose.activity.application
        check(app.packageName.endsWith(".debug"))
        base = File(app.cacheDir, "测试-" + UUID.randomUUID())
        check(base.mkdirs())
        core = Core(app, File(base, "Library"))
        val game = fixture("sample.love",
            "version.jkr" to "TEST",
            "conf.lua" to "function love.conf(t) t.modules.audio = false end",
            "probe.lua" to "return 10\n",
            "main.lua" to """
                assert(require("probe") == 42)
                local name = "marker.txt"
                local fs = love.filesystem
                local n = fs.getInfo(name) and tonumber((fs.read(name))) or 0
                assert(fs.write(name, tostring(n+1)))
                local start = love.timer.getTime()
                function love.update()
                    if love.timer.getTime() - start > 2 then love.event.quit() end
                end
            """.trimIndent())
        val mod = fixture("Sample.zip",
            "Sample.json" to """{"id":"Sample","name":"Sample","version":"1.2","author":["Test"]}""",
            "lovely.toml" to """
                [manifest]
                version = "1.0.0"
                priority = 1
                [[patches]]
                [patches.pattern]
                target = "probe.lua"
                pattern = "return 10"
                position = "at"
                match_indent = true
                payload = "return 42"
            """.trimIndent())
        runBlocking {
            core.prepare()
            val original = core.obj("import_game", "path" to game)
            id = core.obj("create", "game" to original.s("id"), "name" to "移动测试 🎮",
                "presets" to JSONArray(listOf(mod))).s("id")
        }
        val catalog = File(core.root, "catalog")
        catalog.mkdirs()
        for (source in listOf("bmi", "ledger", "thunderstore")) {
            val rows = JSONArray()
            if (source == "bmi") for (n in 1..43) {
                val name = "Card " + n.toString().padStart(2, '0')
                rows.put(JSONObject().put("name", name).put("author", "Artist").put("source", source)
                    .put("version", "1.0").put("key", "bmi:Card$n").put("modId", "Example$n"))
            }
            File(catalog, "$source.json").writeText(JSONObject().put("time", System.currentTimeMillis() / 1000)
                .put("entries", rows).toString())
        }
    }

    @After fun clean() {
        if (::base.isInitialized) base.deleteRecursively()
    }

    private fun visible(text: String): SemanticsNodeInteraction {
        compose.waitUntil(15000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
        return compose.onAllNodesWithText(text).onFirst()
    }

    @Test fun modBrowser() {
        val app = compose.activity.application
        compose.setContent {
            val model = viewModel<LibraryModel> { LibraryModel(app, core, false) }
            CustosTheme { Launcher(model) { error("unexpected launch") } }
        }
        visible("模组").performClick()
        visible("Sample").performClick()
        visible("停用模组").performScrollTo().performClick()
        visible("已启用 0 / 1")
        visible("在线目录").performClick()
        visible("1 / 3")
        visible("下一页").performClick()
        visible("2 / 3")
        visible("Card 21").performClick()
        visible("模组详情")
        compose.onNodeWithContentDescription("关闭").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("Card 43")
        // The search field immediately echoes the query. Wait for an enabled result.
        val card = hasText("Card 43") and hasClickAction() and isEnabled() and !hasSetTextAction()
        compose.waitUntil(15000) { compose.onAllNodes(card).fetchSemanticsNodes().size == 1 }
        compose.onNode(card).assertExists()
        compose.onNodeWithText("Card 21").assertDoesNotExist()
    }

    @Test fun bundledPresetsAndUtf8() {
        runBlocking {
            val item = core.obj("list").rows("instances").single()
            assertEquals("移动测试 🎮", item.s("name"))
            val added = core.obj("create", "game" to item.s("game"), "name" to "内置",
                "presets" to core.presets(), "desktopControls" to true)
            val mods = added.getJSONObject("mods")
            assertTrue(mods.getJSONObject("Steamodded").getBoolean("enabled"))
            assertTrue(mods.getJSONObject("CustosPlatform").getBoolean("enabled"))
            assertFalse(mods.getJSONObject("SilkTouch").getBoolean("enabled"))
        }
    }

    @Test fun gameRelaunch() {
        repeat(2) { n ->
            val plan = runBlocking { core.obj("launch", "instance" to id) }
            val marker = File(plan.s("save"), "marker.txt")
            val log = File(plan.s("log"))
            val alive = File(log.parentFile, "running")
            val activity = compose.activity
            compose.runOnUiThread {
                activity.startActivity(Intent(activity, PlayActivity::class.java).putExtra("plan", plan.toString()))
            }
            // The launcher may regain focus before :game releases its Rust lock.
            val manager = activity.getSystemService(ActivityManager::class.java)
            val gameProcess = activity.packageName + ":game"
            fun gameExited() = manager.runningAppProcesses?.none { it.processName == gameProcess } == true
            val deadline = SystemClock.elapsedRealtime() + 45000
            var sawFrame = false
            while (SystemClock.elapsedRealtime() < deadline) {
                sawFrame = sawFrame || alive.isFile
                if (sawFrame && !alive.exists() && activity.hasWindowFocus() && gameExited()) break
                SystemClock.sleep(80)
            }
            val details = if (log.isFile) log.readText().takeLast(1400) else "no runtime log"
            assertTrue(details, sawFrame && !alive.exists() && gameExited())
            assertEquals(details, (n + 1).toString(), marker.readText())
            assertTrue(details, log.readText().contains("Custos: runtime initialized"))
        }
    }

    @Test fun liveCatalog() {
        Assume.assumeTrue(InstrumentationRegistry.getArguments().getString("custosOnline") == "1")
        runBlocking {
            val sources = listOf("bmi", "thunderstore", "ledger")
            for (source in sources) {
                try { core.call("catalog_refresh", "source" to source) }
                catch (failure: Exception) { throw AssertionError("Refreshing $source", failure) }
                val page = core.obj("catalog_page", "source" to source, "online" to true)
                assertTrue(source, page.getInt("total") > 0)
            }
            val row = core.obj("catalog_page", "source" to "bmi", "online" to true,
                "query" to "Fickle Fox").rows("items").first { it.s("name") == "Fickle Fox" }
            val icon = try { core.call("catalog_icon", "url" to row.s("icon")) as String }
            catch (failure: Exception) { throw AssertionError("Fetching BMI thumbnail", failure) }
            assertTrue(File(icon).isFile)
        }
    }

    @Test fun anonymousSteamHandshake() {
        Assume.assumeTrue(InstrumentationRegistry.getArguments().getString("custosSteam") == "1")
        // The debug fixture has no credential store. Neither render nor log
        // the challenge, and close this session before another test starts.
        runBlocking {
            core.obj("steam_login")
            try {
                val deadline = SystemClock.elapsedRealtime() + 55000
                while (true) {
                    val state = core.obj("steam_status")
                    if (state.s("phase") == "qr") {
                        assertTrue("Unexpected challenge format", state.s("qr").startsWith("https://s.team/q/"))
                        break
                    }
                    check(state.s("phase") != "error") { "Steam connection failed" }
                    check(SystemClock.elapsedRealtime() < deadline) { "Steam handshake timed out" }
                    kotlinx.coroutines.delay(250)
                }
            } finally {
                core.obj("steam_logout")
            }
        }
    }
}
