package com.bernic.custos

import android.app.Application
import android.net.Uri
import androidx.compose.runtime.*
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.io.File
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

internal class LibraryModel(
    application: Application, val core: Core, restoreSession: Boolean
) : AndroidViewModel(application) {
    constructor(application: Application) : this(application, Core(application), true)

    private val vault = SteamVault(application)
    private val prefs = if (restoreSession) application.getSharedPreferences("library", 0) else null
    var catalog by mutableStateOf(JSONObject())
        private set
    var selectedId by mutableStateOf(prefs?.getString("selected", "") ?: "")
        private set
    val current get() = instances.firstOrNull { it.s("id") == selectedId }
    val games get() = catalog.rows("games")
    val instances get() = catalog.rows("instances")
    var steam by mutableStateOf(JSONObject())
        private set
    var steamPending by mutableStateOf(false)
        private set
    private val steamMutex = Mutex()
    var foreground by mutableStateOf(true)
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf("")
    var notice by mutableStateOf("")
    var log by mutableStateOf<String?>(null)
    var details by mutableStateOf<JSONObject?>(null)
    var online by mutableStateOf(false)
        private set
    var source by mutableStateOf("all")
        private set
    var filter by mutableStateOf("all")
        private set
    var query by mutableStateOf("")
        private set
    var page by mutableIntStateOf(1)
        private set
    var mods by mutableStateOf(JSONObject())
        private set
    var reading by mutableStateOf(false)
        private set
    var refreshing by mutableStateOf(false)
        private set
    var failedSources by mutableStateOf(emptyList<String>())
        private set
    private var request: Job? = null
    private val attempted = mutableSetOf<String>()

    init {
        work {
            core.prepare()
            reload()
        }
        if (restoreSession) viewModelScope.launch {
            runCatching {
                val saved = withContext(Dispatchers.IO) { vault.read() }
                if (saved != null) updateSteam("restore", saved)
            }.onFailure { error = "无法恢复 Steam 会话，请重新扫码。" }
            while (isActive) {
                if (foreground || steam.s("phase") == "downloading") {
                    try {
                        updateSteam("status")
                    } catch (e: Exception) {
                        ensureActive()
                        error = "Steam 状态暂时不可用"
                        delay(5000)
                    }
                }
                delay(when (steam.s("phase")) {
                    "signed_out" -> 5000
                    "ready" -> 2400
                    else -> 700
                })
            }
        }
    }

    private fun work(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        viewModelScope.launch {
            try { block() }
            catch (e: Exception) {
                ensureActive()
                error = e.localizedMessage ?: "操作失败"
            } finally {
                busy = false
            }
        }
    }

    private suspend fun reload(id: String = selectedId) {
        catalog = core.obj("list")
        select(instances.firstOrNull { it.s("id") == id }?.s("id")
            ?: instances.firstOrNull()?.s("id").orEmpty())
    }

    fun select(id: String) {
        selectedId = id
        prefs?.edit()?.putString("selected", id)?.apply()
        details = null
        readPage(1)
    }

    private suspend fun updateSteam(action: String, credential: String? = null): Unit = steamMutex.withLock {
        val next = core.obj("steam_$action", "credential" to credential)
        val saved = next.remove("credential") as? String
        if (saved != null) {
            try { withContext(Dispatchers.IO) { vault.save(saved) } }
            catch (_: Exception) { error = "登录成功，但无法在本机保存会话。" }
        }
        val imported = next.s("game").isNotEmpty() && next.s("game") != steam.s("game")
        if (next.s("phase") != "qr") next.remove("qr")
        steam = next
        if (action == "logout") withContext(Dispatchers.IO) { vault.clear() }
        if (imported) {
            notice = "游戏已加入本机游戏库"
            reload()
        }
    }

    fun steamAction(action: String) {
        if (steamPending) return
        steamPending = true
        viewModelScope.launch {
            try { updateSteam(action) }
            catch (_: Exception) { error = "Steam 操作未完成，请检查网络或重新登录。" }
            finally { steamPending = false }
        }
    }

    fun scope(onlineMode: Boolean) {
        details = null
        online = onlineMode
        query = ""
        readPage(1)
    }
    fun search(text: String) {
        details = null
        query = text.take(160)
        readPage(1, query.isNotEmpty())
    }
    fun choose(value: String) {
        details = null
        if (online) source = value else filter = value
        readPage(1)
    }
    fun readPage(number: Int = page, debounce: Boolean = false) {
        if (number != page) details = null
        request?.cancel()
        reading = true
        request = viewModelScope.launch {
            try {
                if (debounce) delay(180)
                val result = core.obj("catalog_page", "online" to online,
                    "source" to if (online) source else "all", "query" to query.trim(),
                    "filter" to if (online) "all" else filter, "instance" to selectedId,
                    "page" to number.coerceAtLeast(1), "perPage" to 20)
                ensureActive()
                mods = result
                page = result.getInt("page")
                if (online && !refreshing) {
                    val old = mods.rows("sources").filter { it.optBoolean("stale") && it.s("id") !in attempted }
                    if (old.isNotEmpty()) refresh(old)
                }
            } catch (e: Exception) {
                ensureActive()
                error = e.localizedMessage ?: "载入目录失败"
            } finally { if (isActive) reading = false }
        }
    }

    fun refresh(sources: List<JSONObject> = mods.rows("sources")) {
        if (refreshing || sources.isEmpty()) return
        refreshing = true
        failedSources = emptyList()
        attempted.addAll(sources.map { it.s("id") })
        viewModelScope.launch {
            try {
                supervisorScope {
                    sources.map { s ->
                        launch {
                            try {
                                core.call("catalog_refresh", "source" to s.s("id"))
                                readPage()
                            } catch (_: Exception) {
                                ensureActive()
                                failedSources = failedSources + s.s("name")
                            }
                        }
                    }.joinAll()
                }
            } finally {
                refreshing = false
            }
        }
    }
    fun create(game: String, name: String, touch: Boolean, selectHome: () -> Unit) = work {
        val result = core.obj("create", "game" to game, "name" to name.trim(),
            "desktopControls" to !touch, "presets" to core.presets())
        reload(result.s("id"))
        selectHome()
    }
    fun edit(op: String, vararg args: Pair<String, Any?>) {
        val id = selectedId
        work {
            val result = core.call(op, "instance" to id, *args)
            details = null
            reload(if (op == "clone") (result as JSONObject).getString("id") else id)
        }
    }
    fun toggle(row: JSONObject, enabled: Boolean) =
        edit("toggle", "mod" to row.s("modId"), "enabled" to enabled)
    fun install(row: JSONObject) =
        edit("catalog_install", "key" to row.s("key"), "version" to row.s("version"), "replace" to row.s("digest"))
    fun launchGame(start: (String) -> Unit) {
        val id = selectedId
        work {
            val result = core.obj("launch", "instance" to id, "platformPreset" to core.preset("CustosPlatform"))
            // Keep Android Binder payloads small, even for large mod collections.
            val instance = result.getJSONObject("instance")
            instance.remove("mods")
            start(result.toString())
        }
    }
    fun logs() = work {
        log = (core.call("logs", "instance" to selectedId) as String).ifBlank { "还没有运行记录" }
    }
    fun clean() = work { notice = "已清理 " + core.call("clean_cache") + " 项缓存" }
    fun importContent(uri: Uri, op: String, id: String, folder: Boolean) = work {
        val v = core.importContent(uri, op, id, folder)
        reload(if (op == "import_bundle") v.s("id") else id)
        notice = "导入完成"
    }
    fun export(uri: Uri, id: String) = work {
        core.export(uri, id)
        notice = "整合包已导出"
    }
}
