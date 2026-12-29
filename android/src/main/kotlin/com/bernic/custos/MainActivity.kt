package com.bernic.custos

import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.Image
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.*

class MainActivity : ComponentActivity() {
    private val model by viewModels<LibraryModel>()
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            CustosTheme {
                Launcher(model) { plan ->
                    startActivity(Intent(this, PlayActivity::class.java).putExtra("plan", plan))
                }
            }
        }
    }
    override fun onStart() { super.onStart(); model.foreground = true }
    override fun onStop() { model.foreground = false; super.onStop() }
}

@Composable
internal fun CustosTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val context = LocalContext.current
    val colors = when {
        Build.VERSION.SDK_INT >= 31 ->
            if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        dark -> darkColorScheme(primary = Color(0xffbac3ff), primaryContainer = Color(0xff29387f),
            onPrimaryContainer = Color(0xffe0e4ff), secondaryContainer = Color(0xff404661))
        else -> lightColorScheme(primary = Color(0xff414fa7), primaryContainer = Color(0xffe0e4ff),
            onPrimaryContainer = Color(0xff152465), secondaryContainer = Color(0xffe2e5ff))
    }
    MaterialTheme(colorScheme = colors, content = content)
}

private enum class Tab(val title: String, val glyph: ImageVector) {
    Home("实例", Icons.Filled.PlayCircle),
    Games("游戏库", Icons.Filled.SportsEsports),
    Mods("模组", Icons.Filled.Extension),
    Packs("整合包", Icons.Filled.Inventory2)
}

internal class Files(val open: (String, Boolean) -> Unit, val export: () -> Unit)

@Composable
private fun rememberFiles(model: LibraryModel): Files {
    var operation by rememberSaveable { mutableStateOf("") }
    var instance by rememberSaveable { mutableStateOf("") }
    val file = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) {
        if (it != null) model.importContent(it, operation, instance, false)
    }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) {
        if (it != null) model.importContent(it, operation, instance, true)
    }
    val create = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) {
        if (it != null) model.export(it, instance)
    }
    return Files(open = { op, tree ->
        operation = op
        instance = model.selectedId
        if (tree) folder.launch(null) else file.launch(arrayOf("*/*"))
    }, export = {
        instance = model.selectedId
        create.launch((model.current?.s("name") ?: "Custos") + ".custospack")
    })
}

@Composable
internal fun Launcher(model: LibraryModel, launch: (String) -> Unit) {
    val files = rememberFiles(model)
    val nav = rememberNavController()
    val entry by nav.currentBackStackEntryAsState()
    val current = Tab.entries.firstOrNull { it.name == entry?.destination?.route } ?: Tab.Home
    fun visit(tab: Tab) {
        if (current != tab) nav.navigate(tab.name) {
            popUpTo(nav.graph.findStartDestination().id) { saveState = true }
            launchSingleTop = true
            restoreState = true
        }
    }
    val snack = remember { SnackbarHostState() }
    LaunchedEffect(model.notice) {
        if (model.notice.isNotBlank()) {
            snack.showSnackbar(model.notice)
            model.notice = ""
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val rail = maxWidth >= 600.dp && maxHeight >= 360.dp
        val expanded = maxWidth >= 900.dp
        Row {
            if (rail) NavigationRail(header = {
                Image(painterResource(R.drawable.custos), "Custos", Modifier.size(48.dp))
            }) {
                Tab.entries.forEach { tab ->
                    NavigationRailItem(selected = current == tab, onClick = { visit(tab) },
                        icon = { Icon(tab.glyph, null) }, label = { Text(tab.title) })
                }
            }
            Scaffold(modifier = Modifier.weight(1f),
                containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                snackbarHost = { SnackbarHost(snack) },
                bottomBar = {
                    if (!rail) NavigationBar {
                        Tab.entries.forEach { tab ->
                            NavigationBarItem(selected = current == tab, onClick = { visit(tab) },
                                icon = { Icon(tab.glyph, null) }, label = { Text(tab.title) })
                        }
                    }
                }) { padding ->
                Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding(),
                    contentAlignment = Alignment.TopCenter) {
                    NavHost(nav, Tab.Home.name, modifier = Modifier.widthIn(max = 1220.dp).fillMaxSize()) {
                        composable(Tab.Home.name) {
                            Home(model, files, launch, { visit(Tab.Games) }, { visit(Tab.Mods) }, expanded)
                        }
                        composable(Tab.Games.name) { Games(model, files, expanded) { visit(Tab.Home) } }
                        composable(Tab.Mods.name) { Mods(model, files, expanded) }
                        composable(Tab.Packs.name) { Packs(model, files) }
                    }
                    if (model.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                }
            }
        }
    }
    if (model.error.isNotBlank()) AlertDialog(onDismissRequest = { model.error = "" },
        title = { Text("操作未完成") }, text = { Text(model.error) },
        confirmButton = { TextButton(onClick = { model.error = "" }) { Text("好") } })
    model.log?.let { log ->
        AlertDialog(onDismissRequest = { model.log = null },
            title = { Text("运行日志") },
            text = {
                SelectionContainer {
                    Text(log, Modifier.verticalScroll(rememberScrollState()),
                        style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
                }
            }, confirmButton = { TextButton(onClick = { model.log = null }) { Text("完成") } })
    }
}

@Composable
internal fun Confirm(title: String, summary: String, button: String, cancel: () -> Unit, accept: () -> Unit) {
    AlertDialog(onDismissRequest = cancel,
        title = { Text(title) }, text = { Text(summary) },
        confirmButton = {
            TextButton(onClick = { cancel(); accept() }) { Text(button, color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton(onClick = cancel) { Text("取消") } })
}
