package com.bernic.custos

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.json.JSONObject

@Composable
internal fun Heading(title: String, trailing: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold)
        trailing()
    }
}

@Composable
internal fun Panel(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(modifier.fillMaxWidth(), shape = MaterialTheme.shapes.extraLarge,
        color = MaterialTheme.colorScheme.surfaceContainerLowest) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
    }
}

@Composable
internal fun Caption(text: String) {
    Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
}

@Composable
internal fun ActionRow(label: String, icon: ImageVector, enabled: Boolean = true, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium).clickable(enabled = enabled, onClick = onClick)
        .heightIn(min = 48.dp).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
        Text(label, Modifier.weight(1f))
        Icon(Icons.Filled.ChevronRight, null, tint = MaterialTheme.colorScheme.outline)
    }
}

@Composable
internal fun InstanceChoice(model: LibraryModel, modifier: Modifier = Modifier) {
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        Row(Modifier.clip(MaterialTheme.shapes.medium)
            .clickable(enabled = model.instances.isNotEmpty() && !model.busy) { open = true }
            .heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(model.current?.s("name") ?: "未创建实例", Modifier.weight(1f, fill = false),
                style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (model.instances.isNotEmpty()) Icon(Icons.Filled.ArrowDropDown, "切换实例")
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            model.instances.forEach { item ->
                DropdownMenuItem(text = { Text(item.s("name")) },
                    leadingIcon = {
                        if (item.s("id") == model.selectedId) Icon(Icons.Filled.Check, "当前实例")
                    }, onClick = { open = false; model.select(item.s("id")) })
            }
        }
    }
}

@Composable
internal fun Home(model: LibraryModel, files: Files, launch: (String) -> Unit,
                  games: () -> Unit, mods: () -> Unit, expanded: Boolean) {
    val current = model.current
    val ready = !model.busy
    var action by rememberSaveable { mutableStateOf("") }
    var name by rememberSaveable { mutableStateOf("") }
    Column(Modifier.fillMaxSize().padding(horizontal = if (expanded) 32.dp else 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Spacer(Modifier.height(4.dp))
        Heading("实例") {
            FilledTonalButton(onClick = games) { Icon(Icons.Filled.Add, null); Text("新建实例") }
        }
        if (current == null) {
            if (ready) Panel {
                Icon(Icons.Filled.Style, null, Modifier.size(52.dp), tint = MaterialTheme.colorScheme.primary)
                Text("创建第一个实例", style = MaterialTheme.typography.titleLarge)
                Caption("每个实例都有独立的存档和模组。先从 Steam 下载游戏，或导入你已有的游戏文件。")
                Button(onClick = games) { Text("打开游戏库") }
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                if (expanded) LazyColumn(Modifier.width(264.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(model.instances, key = { it.s("id") }) { item ->
                        Surface(selected = item.s("id") == model.selectedId,
                            onClick = { model.select(item.s("id")) }, enabled = ready,
                            shape = MaterialTheme.shapes.large,
                            color = if (item.s("id") == model.selectedId) MaterialTheme.colorScheme.secondaryContainer
                                    else MaterialTheme.colorScheme.surface) {
                            Column(Modifier.fillMaxWidth().padding(16.dp)) {
                                Text(item.s("name"), fontWeight = FontWeight.Bold)
                                Caption(model.games.find { it.s("id") == item.s("game") }?.s("version").orEmpty())
                            }
                        }
                    }
                }
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    val colors = MaterialTheme.colorScheme
                    Column(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.extraLarge)
                        .background(Brush.linearGradient(listOf(colors.primaryContainer, colors.secondaryContainer)))
                        .padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("BALATRO", style = MaterialTheme.typography.labelLarge, color = colors.primary)
                        if (expanded) Text(current.s("name"), style = MaterialTheme.typography.headlineSmall)
                        else InstanceChoice(model)
                        val version = model.games.firstOrNull { it.s("id") == current.s("game") }?.s("version")
                        val installed = current.getJSONObject("mods")
                        val enabled = installed.keys().asSequence().count { installed.getJSONObject(it).optBoolean("enabled") }
                        Text("$version   ·   已启用 $enabled 个模组", style = MaterialTheme.typography.bodyMedium)
                        Button(onClick = { model.launchGame(launch) }, enabled = ready,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                            Icon(Icons.Filled.PlayArrow, null)
                            Spacer(Modifier.width(8.dp))
                            Text("开始游戏")
                        }
                    }
                    Panel {
                        ActionRow("管理模组", Icons.Filled.Extension, ready, mods)
                        SwitchRow("移动拖放操作",
                            current.optJSONObject("mods")?.optJSONObject("SilkTouch")?.optBoolean("enabled") == true,
                            ready) { value ->
                            if (current.getJSONObject("mods").has("SilkTouch"))
                                model.edit("toggle", "mod" to "SilkTouch", "enabled" to value)
                            else model.edit("install", "path" to model.core.preset("SilkTouch"))
                        }
                        SwitchRow("游戏触感", current.optBoolean("haptics", true), ready) {
                            model.edit("haptics", "enabled" to it)
                        }
                    }
                    Panel {
                        Text("实例管理", style = MaterialTheme.typography.titleMedium)
                        ActionRow("重命名", Icons.Filled.Edit, ready) { name = current.s("name"); action = "rename" }
                        ActionRow("复制实例", Icons.Filled.ContentCopy, ready) {
                            name = current.s("name") + " 副本"; action = "clone"
                        }
                        ActionRow("导入存档文件夹", Icons.Filled.FolderOpen, ready) { files.open("import_slot", true) }
                        ActionRow("运行日志", Icons.Filled.Description, ready, model::logs)
                        ActionRow("清理未使用的缓存", Icons.Filled.CleaningServices, ready) { action = "clean" }
                        TextButton(onClick = { action = "delete" }, enabled = ready) {
                            Text("删除实例", color = colors.error)
                        }
                    }
                    Spacer(Modifier.height(16.dp))
                }
            }
        }
    }
    val cancel = { action = "" }
    when (action) {
        "delete" -> Confirm("删除「" + current?.s("name") + "」？", "将同时删除这个实例的存档和运行日志。",
            "删除", cancel) { model.edit("delete") }
        "clean" -> Confirm("清理缓存？", "移除所有实例都不再引用的模组和旧的启动缓存。", "清理", cancel, model::clean)
        "clone", "rename" -> AlertDialog(onDismissRequest = cancel,
            title = { Text(if (action == "clone") "复制实例" else "重命名") },
            text = { OutlinedTextField(name, { name = it.take(80) }, label = { Text("实例名称") }, singleLine = true) },
            confirmButton = {
                TextButton(enabled = name.isNotBlank(), onClick = { model.edit(action, "name" to name.trim()); cancel() }) {
                    Text("保存")
                }
            }, dismissButton = { TextButton(onClick = cancel) { Text("取消") } })
    }
}

@Composable
internal fun SwitchRow(label: String, checked: Boolean, enabled: Boolean, change: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Switch(checked, change, enabled = enabled)
    }
}

@Composable
internal fun Packs(model: LibraryModel, files: Files) {
    var confirm by rememberSaveable { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Heading("整合包")
        Panel {
            Icon(Icons.Filled.Inventory2, null, Modifier.size(40.dp), tint = MaterialTheme.colorScheme.primary)
            Text("从整合包创建实例", style = MaterialTheme.typography.titleLarge)
            Caption("使用 .custospack 中的模组和启用状态。请先在游戏库准备相同的游戏版本。")
            Button(onClick = { files.open("import_bundle", false) }, enabled = !model.busy) {
                Text("选择整合包")
            }
        }
        if (model.current != null) Panel {
            InstanceChoice(model)
            Caption("导出的整合包只包含模组和实例配置。游戏、平台适配和存档保留在本机。")
            ActionRow("导出整合包", Icons.Filled.IosShare, !model.busy, files.export)
            ActionRow("用整合包替换模组", Icons.Filled.SwapHoriz, !model.busy) { confirm = true }
        }
    }
    if (confirm) Confirm("替换「" + model.current?.s("name") + "」的模组？",
        "存档会保留。选择文件后将替换这个实例的普通模组和启用状态。", "选择文件", { confirm = false }) {
        files.open("apply_pack", false)
    }
}
