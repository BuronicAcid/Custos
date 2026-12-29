@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.bernic.custos

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.LruCache
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONObject

private val queue = Semaphore(4)
private val icons = object : LruCache<String, Bitmap>(16 * 1024 * 1024) {
    override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
}

private fun decode(path: String): Bitmap? {
    if (path.isBlank()) return null
    val config = BitmapFactory.Options().apply { inJustDecodeBounds = true; inSampleSize = 1 }
    BitmapFactory.decodeFile(path, config)
    if (config.outWidth !in 1..16384 || config.outHeight !in 1..16384) return null
    config.inJustDecodeBounds = false
    while (maxOf(config.outWidth, config.outHeight) / config.inSampleSize > 512) config.inSampleSize *= 2
    return BitmapFactory.decodeFile(path, config)
}

@Composable
private fun ModIcon(core: Core, row: JSONObject, size: Int = 64) {
    val local = row.s("localIcon")
    val remote = row.s("icon")
    val key = "$local\n$remote"
    val bitmap by produceState(icons.get(key), key) {
        value = icons.get(key)
        if (value != null || (local.isEmpty() && remote.isEmpty())) return@produceState
        value = queue.withPermit {
            withContext(Dispatchers.IO) {
                val result = icons.get(key) ?: decode(local) ?: if (remote.isNotEmpty()) {
                    val path = runCatching { core.call("catalog_icon", "url" to remote) }.getOrNull()
                    (path as? String)?.let(::decode)
                } else null
                if (result != null) icons.put(key, result)
                result
            }
        }
    }
    val colors = MaterialTheme.colorScheme
    Box(Modifier.size(size.dp).clip(MaterialTheme.shapes.large)
        .background(Brush.linearGradient(listOf(colors.primaryContainer, colors.tertiaryContainer))),
        contentAlignment = Alignment.Center) {
        val img = bitmap
        if (img != null) Image(img.asImageBitmap(), null, Modifier.fillMaxSize(),
            contentScale = if (img.width > img.height * 1.25f) ContentScale.Fit else ContentScale.Crop)
        else if (row.s("modId") == "CustosPlatform")
            Image(painterResource(R.drawable.custos), null, Modifier.fillMaxSize())
        else Text(row.s("name").filter { it.isLetterOrDigit() }.take(2).uppercase(),
            fontWeight = FontWeight.Black, color = colors.onPrimaryContainer,
            style = MaterialTheme.typography.titleLarge)
    }
}

private fun JSONObject.sourceName() = when (s("source")) {
    "bmi" -> "BMI"
    "ledger" -> "Mod Ledger"
    "thunderstore" -> "Thunderstore"
    else -> "本机"
}
private fun JSONObject.version() = if (s("version") == "HEAD") "默认分支" else s("version")

@Composable
internal fun Mods(model: LibraryModel, files: Files, expanded: Boolean) {
    val grid = rememberLazyGridState()
    val result = model.mods
    val rows = remember(result) { result.rows("items") }
    val selected = model.details
    val pages = result.optInt("pages", 1)
    val focus = LocalFocusManager.current
    LaunchedEffect(model.page, model.online, model.source, model.filter, model.selectedId, model.query) {
        grid.scrollToItem(0)
    }
    Row(Modifier.fillMaxSize()) {
        Column(Modifier.weight(1f)) {
            LazyVerticalGrid(GridCells.Adaptive(292.dp), Modifier.weight(1f), state = grid,
                contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                item(key = "controls", span = { GridItemSpan(maxLineSpan) }) { CatalogControls(model, files) }
                if (rows.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                    Box(Modifier.fillMaxWidth().heightIn(min = 160.dp), contentAlignment = Alignment.Center) {
                        if (model.reading || model.refreshing) CircularProgressIndicator()
                        else Caption(when {
                            model.query.isNotBlank() -> "没有符合条件的模组"
                            !model.online -> "还没有模组，可以先浏览在线目录"
                            else -> "暂无可显示的模组，请刷新目录"
                        })
                    }
                }
                items(rows, key = { it.s("key") }) { row ->
                    val active = !model.reading && !model.busy
                    val status = if (row.isNull("enabled")) "" else if (row.optBoolean("enabled")) "已启用" else "已停用"
                    Surface(onClick = { focus.clearFocus(); model.details = row }, enabled = active,
                        shape = MaterialTheme.shapes.large,
                        color = if (selected?.s("key") == row.s("key")) MaterialTheme.colorScheme.secondaryContainer
                            else MaterialTheme.colorScheme.surfaceContainerLowest) {
                        Row(Modifier.fillMaxWidth().heightIn(min = 100.dp).padding(12.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            ModIcon(model.core, row)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text(row.s("name"), style = MaterialTheme.typography.titleMedium,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(listOf(row.s("author"), row.version()).filter(String::isNotBlank).joinToString(" · "),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(listOf(row.sourceName(), status).filter(String::isNotBlank).joinToString(" · "),
                                    style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                            }
                            if (!model.online) Switch(row.optBoolean("enabled"), { model.toggle(row, it) },
                                enabled = active, modifier = Modifier.semantics { contentDescription = row.s("name") })
                            else Icon(Icons.Filled.ChevronRight, null, tint = MaterialTheme.colorScheme.outline)
                        }
                    }
                }
            }
            if (pages > 1) Surface(tonalElevation = 2.dp) {
                var open by remember { mutableStateOf(false) }
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = { focus.clearFocus(); model.readPage(model.page - 1) },
                        enabled = !model.reading && model.page > 1) {
                        Icon(Icons.Filled.ChevronLeft, null); Text("上一页")
                    }
                    Box {
                        TextButton(onClick = { open = true }) {
                            Text(model.page.toString() + " / " + pages)
                            Icon(Icons.Filled.ArrowDropDown, "跳转页码")
                        }
                        DropdownMenu(open, { open = false }) {
                            (1..pages).forEach { n ->
                                DropdownMenuItem(text = { Text("第 $n 页") },
                                    onClick = { open = false; model.readPage(n) })
                            }
                        }
                    }
                    TextButton(onClick = { focus.clearFocus(); model.readPage(model.page + 1) },
                        enabled = !model.reading && model.page < pages) {
                        Text("下一页"); Icon(Icons.Filled.ChevronRight, null)
                    }
                }
            }
        }
        if (selected != null && expanded) {
            BackHandler { if (!model.busy) model.details = null }
            Surface(Modifier.width(352.dp).fillMaxHeight(), tonalElevation = 1.dp) {
                Details(model, selected)
            }
        }
    }
    if (selected != null && !expanded) {
        ModalBottomSheet(onDismissRequest = { if (!model.busy) model.details = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            Details(model, selected)
        }
    }
}

@Composable
private fun CatalogControls(model: LibraryModel, files: Files) {
    val result = model.mods
    var importing by remember { mutableStateOf(false) }
    var choosing by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val colors = MaterialTheme.colorScheme
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Heading("模组") {
            Box {
                if (model.current != null) FilledTonalButton(enabled = !model.busy, onClick = { importing = true }) {
                    Icon(Icons.Filled.Add, null); Text("导入")
                }
                DropdownMenu(importing, { importing = false }) {
                    DropdownMenuItem(text = { Text("选择 ZIP") }, onClick = { importing = false; files.open("install", false) })
                    DropdownMenuItem(text = { Text("选择文件夹") }, onClick = { importing = false; files.open("install", true) })
                }
            }
        }
        Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.large)
            .background(Brush.linearGradient(listOf(colors.primaryContainer, colors.tertiaryContainer)))
            .padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            InstanceChoice(model, Modifier.weight(1f))
            Text("已启用 " + result.optInt("enabledCount") + " / " + result.optInt("installedCount"),
                style = MaterialTheme.typography.labelLarge)
        }
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            listOf("已安装", "在线目录").forEachIndexed { i, text ->
                SegmentedButton(selected = model.online == (i == 1), onClick = {
                    if (model.online != (i == 1)) model.scope(i == 1)
                }, shape = SegmentedButtonDefaults.itemShape(i, 2)) { Text(text) }
            }
        }
        OutlinedTextField(model.query, model::search, Modifier.fillMaxWidth(), singleLine = true,
            shape = MaterialTheme.shapes.extraLarge, placeholder = { Text("搜索名称、作者或类别") },
            leadingIcon = { Icon(Icons.Filled.Search, null) },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }),
            trailingIcon = { if (model.query.isNotEmpty()) IconButton(onClick = { model.search("") }) {
                Icon(Icons.Filled.Close, "清空搜索")
            } })
        Row(verticalAlignment = Alignment.CenterVertically) {
            val choices = if (model.online) listOf("all" to "全部来源") +
                result.rows("sources").map { it.s("id") to it.s("name") }
            else listOf("all" to "全部模组", "enabled" to "已启用", "disabled" to "已停用")
            val selected = if (model.online) model.source else model.filter
            Box(Modifier.weight(1f)) {
                TextButton(onClick = { choosing = true }) {
                    Icon(Icons.Filled.FilterList, null)
                    Spacer(Modifier.width(8.dp))
                    Text(choices.firstOrNull { it.first == selected }?.second ?: "全部来源",
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                DropdownMenu(choosing, { choosing = false }) {
                    for ((id, label) in choices) DropdownMenuItem(text = { Text(label) },
                        trailingIcon = { if (id == selected) Icon(Icons.Filled.Check, null) },
                        onClick = { choosing = false; model.choose(id) })
                }
            }
            Caption(result.optInt("total").toString() + " 个")
            if (model.online) {
                if (model.refreshing) CircularProgressIndicator(Modifier.padding(12.dp).size(24.dp), strokeWidth = 2.dp)
                else IconButton(onClick = { model.refresh() }) { Icon(Icons.Filled.Refresh, "刷新全部来源") }
            }
        }
        if (model.online && model.failedSources.isNotEmpty()) {
            Caption(model.failedSources.joinToString("、") + " 刷新失败，已保留可用的目录。")
        }
    }
}
@Composable
private fun Details(model: LibraryModel, row: JSONObject) {
    val context = LocalContext.current
    val local = row.s("key").startsWith("local:")
    val enabled = row.optBoolean("enabled")
    val installed = !row.isNull("enabled")
    val instance = model.current?.s("name")
    var confirm by remember(row.s("key")) { mutableStateOf(false) }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("模组详情", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
            IconButton(onClick = { model.details = null }, enabled = !model.busy) { Icon(Icons.Filled.Close, "关闭") }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            ModIcon(model.core, row, 88)
            Column(Modifier.weight(1f)) {
                Text(row.s("name"), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                Caption(row.s("author"))
                Text(row.sourceName(), color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium)
            }
        }
        if (row.s("description").isNotBlank()) Text(row.s("description").take(8000))
        HorizontalDivider()
        for ((key, value) in listOf("版本" to row.version(), "模组 ID" to row.s("modId"),
            "已安装" to if (!local) row.s("installedVersion") else "",
            "分类" to row.labels("categories"), "依赖" to row.labels("dependencies"),
            "更新日期" to row.s("updated").take(10), "下载量" to row.s("downloads"))) {
            if (value.isNotBlank()) Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Box(Modifier.width(80.dp)) { Caption(key) }
                Text(value, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            }
        }
        val uri = Uri.parse(row.s("link"))
        if (uri.scheme == "https" && uri.host in listOf("github.com", "thunderstore.io")) {
            TextButton(onClick = {
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
                    .onFailure { model.error = "找不到可打开链接的浏览器" }
            }) {
                Icon(Icons.AutoMirrored.Filled.OpenInNew, null); Spacer(Modifier.width(8.dp)); Text("打开项目主页")
            }
        }
        if (model.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (instance == null) Caption("请先在游戏库创建实例。")
        else if (local) {
            Button(onClick = { model.toggle(row, !enabled) }, enabled = !model.busy, modifier = Modifier.fillMaxWidth()) {
                Text(if (enabled) "停用模组" else "启用模组")
            }
            TextButton(onClick = { confirm = true }, enabled = !model.busy, modifier = Modifier.fillMaxWidth()) {
                Text("从「$instance」移除", color = MaterialTheme.colorScheme.error)
            }
        } else {
            Caption(if (row.s("source") == "ledger") "安装项目默认分支，可能包含开发中的改动。依赖需另行安装。"
                else "只安装你信任的模组，依赖需另行安装。")
            Button(onClick = { if (installed) confirm = true else model.install(row) },
                enabled = !model.busy, modifier = Modifier.fillMaxWidth()) {
                Text(if (installed) "替换「$instance」中的版本" else "安装到「$instance」")
            }
        }
        Spacer(Modifier.height(12.dp))
    }
    if (confirm) Confirm(if (local) "移除模组？" else "替换已安装版本？",
        "将修改「$instance」中的 " + row.s("name") + "。", if (local) "移除" else "替换", { confirm = false }) {
        if (local) model.edit("remove_mod", "mod" to row.s("modId")) else model.install(row)
    }
}
