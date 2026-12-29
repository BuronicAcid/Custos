package com.bernic.custos

import android.app.ActivityManager
import android.app.Application
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Process
import java.io.File
import kotlinx.coroutines.*
import org.json.JSONObject
import org.love2d.android.GameActivity

// The launcher's Steam session stays in its original process. LÖVE, LuaJIT
// and the active-instance lock live only for the lifetime of :game.
class PlayActivity : GameActivity() {
    private external fun setGameEnv(name: ByteArray, value: ByteArray): Boolean

    private val link = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) = Unit
        override fun onServiceDisconnected(name: ComponentName?) = Unit
    }
    private var bound = false
    private lateinit var visible: File

    override fun onCreate(state: Bundle?) {
        val plan = JSONObject(requireNotNull(intent.getStringExtra("plan")))
        val instance = plan.getJSONObject("instance")
        val dir = File(plan.getString("log")).parentFile!!
        visible = File(dir, "foreground")
        val marker = File(dir, "running")
        val env = mapOf(
            "CUSTOS_GAME" to plan.getString("game"),
            "CUSTOS_INSTANCE" to instance.getString("id"),
            "CUSTOS_SAVE" to plan.getString("save"),
            "CUSTOS_RUN_LOG" to plan.getString("log"),
            "CUSTOS_RUNNING" to marker.path,
            "CUSTOS_HAPTICS" to if (instance.optBoolean("haptics", true)) "1" else "0",
            "LOVELY_MOD_DIR" to plan.getString("mods"),
            "CUSTOS_LOVELY" to File(applicationInfo.nativeLibraryDir, "libcustos_lovely.so").path,
            "CUSTOS_PHYSFS" to "liblove.so",
            "CUSTOS_LUA" to "liblove.so"
        )
        System.loadLibrary("custos_core")
        System.loadLibrary("custos_jni")
        env.forEach { (name, value) ->
            check(setGameEnv(name.toByteArray(), value.toByteArray())) { "Cannot set $name" }
        }
        val service = Intent(this, GameConnection::class.java)
            .putExtra("id", instance.getString("id")).putExtra("game", instance.getString("game"))
            .putExtra("dir", dir.path).putExtra("pid", Process.myPid())
        bound = bindService(service, link, Context.BIND_AUTO_CREATE)
        super.onCreate(state)
    }
    override fun onResume() {
        super.onResume()
        // Reporting is optional. A storage error must not crash a live game.
        runCatching { visible.createNewFile() }
    }
    override fun onPause() {
        visible.delete()
        super.onPause()
    }
    override fun onDestroy() {
        visible.delete()
        if (bound) unbindService(link)
        super.onDestroy()
        // SDL keeps native globals alive across Activities. This private
        // process owns no launcher UI and is never reused across instances.
        val name = if (Build.VERSION.SDK_INT >= 28) Application.getProcessName()
        else getSystemService(ActivityManager::class.java).runningAppProcesses
            ?.firstOrNull { it.pid == Process.myPid() }?.processName
        if (isFinishing && name == "$packageName:game") {
            Process.killProcess(Process.myPid())
        }
    }
}

// Bound by the foreground game process. Android disconnects this service even
// after a native crash, so a stale marker alone can never keep playtime alive.
class GameConnection : Service() {
    private var job: Job? = null
    private val worker = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    override fun onBind(intent: Intent): IBinder {
        val id = requireNotNull(intent.getStringExtra("id"))
        val game = requireNotNull(intent.getStringExtra("game"))
        val dir = File(requireNotNull(intent.getStringExtra("dir")))
        val pid = intent.getIntExtra("pid", 0)
        val marker = File(dir, "running")
        val foreground = File(dir, "foreground")
        val core = Core(applicationContext)
        val previous = job
        job = worker.launch {
            previous?.cancelAndJoin()
            var playing = false
            try {
                while (isActive) {
                    val ready = foreground.isFile && marker.isFile &&
                        System.currentTimeMillis() - marker.lastModified() in 0..6500
                    if (ready != playing) {
                        try {
                            core.call("steam_play", "id" to id, "game" to game, "pid" to pid, "active" to ready)
                            playing = ready
                        } catch (e: Exception) {
                            ensureActive()
                            delay(2000)
                        }
                    }
                    delay(400)
                }
            } finally {
                withContext(NonCancellable) {
                    runCatching { core.call("steam_play", "id" to id, "active" to false) }
                }
            }
        }
        return Binder()
    }
    override fun onUnbind(intent: Intent?): Boolean {
        job?.cancel()
        return false
    }
    override fun onDestroy() {
        worker.cancel()
        super.onDestroy()
    }
}
