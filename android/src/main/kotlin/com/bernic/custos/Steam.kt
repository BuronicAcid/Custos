package com.bernic.custos

import android.app.Activity
import android.graphics.Bitmap
import android.view.WindowManager
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

@Composable
internal fun Games(model: LibraryModel, files: Files, expanded: Boolean, home: () -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(if (expanded) 32.dp else 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Heading("游戏库") {
            FilledTonalButton(onClick = { files.open("import_game", false) }, enabled = !model.busy) {
                Icon(Icons.Filled.FileOpen, null)
                Spacer(Modifier.width(8.dp))
                Text("导入文件")
            }
        }
        if (expanded) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Box(Modifier.weight(1f)) { SteamCard(model) }
                Box(Modifier.weight(1f)) { NewInstance(model, home) }
            }
        } else {
            SteamCard(model)
            NewInstance(model, home)
        }
    }
}

@Composable
private fun NewInstance(model: LibraryModel, home: () -> Unit) {
    Panel {
        Text("本机游戏", style = MaterialTheme.typography.titleLarge)
        val games = model.games
        if (games.isEmpty()) {
            Caption("从 Steam 下载，或导入自己持有的 Balatro.love 或 Balatro.exe。")
            return@Panel
        }
        var game by rememberSaveable { mutableStateOf("") }
        var name by rememberSaveable { mutableStateOf("") }
        var touch by rememberSaveable { mutableStateOf(false) }
        val selected = games.firstOrNull { it.s("id") == game } ?: games.first()
        games.forEach { item ->
            val active = selected.s("id") == item.s("id")
            Surface(selected = active, onClick = { game = item.s("id") },
                shape = MaterialTheme.shapes.large,
                color = if (active) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surface) {
                Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = active, onClick = null)
                    Spacer(Modifier.width(16.dp))
                    Column {
                        Text("Balatro  " + item.s("version"), fontWeight = FontWeight.Medium)
                        Caption(item.s("id").take(12))
                    }
                }
            }
        }
        OutlinedTextField(name, { name = it.take(80) }, Modifier.fillMaxWidth(), singleLine = true,
            label = { Text("新实例名称") }, placeholder = { Text("例如 日常游玩") })
        SwitchRow("移动拖放操作", touch, !model.busy) { touch = it }
        Caption(if (touch) "拖动商品进行购买。" else "保留桌面版点选和购买按钮。")
        Button(onClick = { model.create(selected.s("id"), name, touch, home) },
            enabled = !model.busy && name.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
            Text("创建实例")
        }
    }
}

@Composable
private fun SteamCard(model: LibraryModel) {
    var askLogout by remember { mutableStateOf(false) }
    val state = model.steam
    val phase = state.s("phase")
    val ready = !model.steamPending
    Panel {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Steam", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            if (state.s("account").isNotEmpty()) TextButton(onClick = { askLogout = true }, enabled = ready) {
                Text("退出登录")
            }
        }
        if (state.s("account").isNotEmpty()) Text(state.s("account"), fontWeight = FontWeight.Medium)
        when (phase) {
            "signed_out" -> {
                Caption("使用持有 Balatro 的账号验证许可、下载游戏和同步在线游玩时长。")
                Button(onClick = { model.steamAction("login") }, enabled = ready) {
                    Icon(Icons.Filled.QrCodeScanner, null)
                    Spacer(Modifier.width(8.dp))
                    Text("扫码登录 Steam")
                }
            }
            "qr" -> {
                SteamCode(state.s("qr"))
                Caption("用另一台设备的 Steam 令牌扫描刚刚由自己发起的二维码，核对设备名称后确认。")
                TextButton(onClick = { model.steamAction("cancel") }, enabled = ready) { Text("取消登录") }
            }
            "ready" -> {
                SteamSummary(state)
                if (state.optBoolean("owned")) {
                    Button(onClick = { model.steamAction("download") }, enabled = ready) {
                        Text("从 Steam 下载 Balatro")
                    }
                }
                OutlinedButton(onClick = { model.steamAction("refresh") }, enabled = ready) { Text("刷新许可和时长") }
            }
            "downloading" -> {
                val progress = state.optDouble("progress", 0.0).toFloat().coerceIn(0f, 1f)
                LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
                Text("正在下载并校验  " + (progress * 100).toInt() + "%")
                TextButton(onClick = { model.steamAction("cancel") }, enabled = ready) { Text("取消下载") }
            }
            "error" -> {
                Button(onClick = { model.steamAction("login") }, enabled = ready) { Text("重新扫码") }
                if (state.s("account").isNotEmpty()) OutlinedButton(onClick = { model.steamAction("refresh") },
                    enabled = ready) { Text("重新连接") }
            }
            else -> {
                LinearProgressIndicator(Modifier.fillMaxWidth())
                Caption(when (phase) {
                    "checking" -> "正在验证 Balatro 许可…"
                    "reconnecting" -> "正在重新连接 Steam…"
                    else -> "正在连接 Steam…"
                })
                if (phase == "connecting") TextButton(onClick = { model.steamAction("cancel") }) { Text("取消") }
            }
        }
        if (state.s("error").isNotBlank()) Text(state.s("error"), color = MaterialTheme.colorScheme.error)
    }
    if (askLogout) Confirm("退出 Steam？", "清除本机保存的登录信息，已下载的游戏和存档会保留。", "退出",
        { askLogout = false }) { model.steamAction("logout") }
}

@Composable
private fun SteamSummary(state: JSONObject) {
    val minutes = state.optInt("minutes", -1)
    Text(if (state.optBoolean("owned")) "已验证 Balatro 许可" else "当前账号没有 Balatro 许可")
    if (minutes >= 0) Caption("Steam 总时长  " + (minutes / 60) + " 小时 " + minutes % 60 + " 分钟")
    if (state.optBoolean("blocked")) Caption("其他设备正在游玩，已暂停同步。")
    else if (state.optBoolean("playing")) Caption("正在同步游玩时长")
    else if (state.optBoolean("owned")) Caption("从 Steam 下载并进入游戏后，自动同步在线游玩时长。")
}

@Composable
private fun SteamCode(challenge: String) {
    val window = (LocalContext.current as? Activity)?.window
    DisposableEffect(window) {
        val secure = WindowManager.LayoutParams.FLAG_SECURE
        val had = (window?.attributes?.flags?.and(secure) ?: 0) != 0
        window?.addFlags(secure)
        onDispose { if (!had) window?.clearFlags(secure) }
    }
    if (!challenge.startsWith("https://s.team/q/")) {
        Caption("登录码暂时不可用，请取消后再试。")
        return
    }
    val image by produceState<Bitmap?>(null, challenge) {
        this.value = null
        this.value = withContext(Dispatchers.Default) {
            val code = QRCodeWriter().encode(challenge, BarcodeFormat.QR_CODE, 800, 800, mapOf(EncodeHintType.MARGIN to 4))
            val pixels = IntArray(code.width * code.height) { i ->
                if (code[i % code.width, i / code.width]) android.graphics.Color.BLACK else android.graphics.Color.WHITE
            }
            Bitmap.createBitmap(pixels, code.width, code.height, Bitmap.Config.ARGB_8888)
        }
    }
    Box(Modifier.fillMaxWidth().height(248.dp), contentAlignment = Alignment.Center) {
        val qr = image
        if (qr == null) CircularProgressIndicator()
        else Image(qr.asImageBitmap(), "Steam 登录二维码", Modifier.size(248.dp), filterQuality = FilterQuality.None)
    }
}
