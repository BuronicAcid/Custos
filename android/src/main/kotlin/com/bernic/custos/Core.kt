package com.bernic.custos

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.io.InputStream
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal fun JSONObject.s(key: String): String = if (isNull(key)) "" else optString(key)
internal fun JSONObject.rows(key: String): List<JSONObject> {
    val a = optJSONArray(key) ?: return emptyList()
    return List(a.length()) { a.getJSONObject(it) }
}
internal fun JSONObject.labels(key: String): String {
    val a = optJSONArray(key) ?: return ""
    return (0 until a.length()).joinToString(" · ") { a.getString(it) }
}

internal class Core(private val context: Context, val root: File = File(context.filesDir, "Library")) {
    companion object {
        init {
            System.loadLibrary("custos_core")
            System.loadLibrary("custos_jni")
        }
    }
    private external fun invoke(library: ByteArray, request: ByteArray): ByteArray?
    private val runtime = File(context.filesDir, "Runtime")
    private val input = root.absolutePath.toByteArray()

    suspend fun call(op: String, vararg args: Pair<String, Any?>): Any = withContext(Dispatchers.IO) {
        val body = JSONObject().put("op", op)
        for ((key, value) in args) body.put(key, value)
        val result = invoke(input, body.toString().toByteArray()) ?: error("无法读取本地游戏库")
        val reply = JSONObject(result.decodeToString())
        if (reply.has("error")) error(reply.getString("error"))
        reply.get("value")
    }
    suspend fun obj(op: String, vararg args: Pair<String, Any?>) = call(op, *args) as JSONObject

    suspend fun prepare() = withContext(Dispatchers.IO) {
        root.mkdirs()
        runtime.mkdirs()
        // A release can update a preset without editing any existing instance.
        for (path in listOf("custos.love", "Presets/Steamodded.zip", "Presets/CustosPlatform.zip",
                            "Presets/SilkTouch.zip")) {
            val item = File(runtime, path)
            item.parentFile!!.mkdirs()
            val file = AtomicFile(item)
            val output = file.startWrite()
            try {
                context.assets.open(path).use { it.copyTo(output) }
                file.finishWrite(output)
            } catch (e: Exception) {
                file.failWrite(output)
                throw e
            }
        }
    }
    fun preset(name: String) = File(runtime, "Presets/$name.zip").absolutePath
    fun presets() = JSONArray(listOf("CustosPlatform", "Steamodded", "SilkTouch").map(::preset))

    suspend fun importContent(uri: Uri, op: String, instance: String, folder: Boolean): JSONObject =
        withContext(Dispatchers.IO) {
            val stage = File(context.cacheDir, UUID.randomUUID().toString())
            check(stage.mkdir())
            try {
                val resolver = context.contentResolver
                var left = 2L * 1024 * 1024 * 1024
                var files = 0
                fun stream(source: Uri, dest: File) {
                    check(!dest.exists()) { "文件名重复" }
                    val input = resolver.openInputStream(source) ?: error("无法读取所选文件")
                    input.use { it.copyLimited(dest, left) }
                    left -= dest.length()
                }
                fun checked(name: String?): String {
                    val value = name?.trim() ?: error("文件名为空")
                    require(value.isNotBlank() && value !in setOf(".", "..") &&
                            value.none { it == '/' || it == '\\' || it == ':' || it.isISOControl() }) {
                        "文件名不可用"
                    }
                    return value
                }
                fun copy(doc: DocumentFile, parent: File, depth: Int): File {
                    check(++files <= 65000 && depth <= 64) { "文件夹过大或嵌套过深" }
                    val dest = File(parent, checked(doc.name))
                    if (doc.isDirectory) {
                        check(dest.mkdir()) { "无法创建文件夹" }
                        doc.listFiles().forEach { copy(it, dest, depth + 1) }
                    } else stream(doc.uri, dest)
                    return dest
                }
                val path = if (folder) {
                    copy(DocumentFile.fromTreeUri(context, uri) ?: error("无法打开文件夹"), stage, 0)
                } else {
                    val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                        ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "import.zip"
                    File(stage, checked(name)).also { stream(uri, it) }
                }
                obj(op, "path" to path.absolutePath, "instance" to instance, "presets" to presets())
            } finally {
                stage.deleteRecursively()
            }
        }

    suspend fun export(uri: Uri, instance: String) = withContext(Dispatchers.IO) {
        val path = File(context.cacheDir, "${UUID.randomUUID()}.custospack")
        try {
            call("export_bundle", "instance" to instance, "kind" to "pack", "path" to path.absolutePath)
            val target = context.contentResolver.openOutputStream(uri, "wt") ?: error("无法写入目标")
            target.use { out -> path.inputStream().use { it.copyTo(out) } }
        } finally {
            path.delete()
        }
    }
}

private fun InputStream.copyLimited(path: File, maximum: Long) {
    val buffer = ByteArray(65536)
    var total = 0L
    path.outputStream().use { out ->
        while (true) {
            val n = read(buffer)
            if (n < 0) break
            total += n
            require(total <= maximum) { "所选内容超过 2 GiB" }
            out.write(buffer, 0, n)
        }
    }
}

// No token enters the game library, a saved UI state, or a log.
internal class SteamVault(context: Context) {
    private val alias = "com.bernic.custos.steam"
    private val file = AtomicFile(File(context.noBackupFilesDir, "session.bin"))
    private fun store() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private fun key(): SecretKey {
        val existing = store().getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return generator.generateKey()
    }
    fun read(): String? {
        if (!file.baseFile.isFile) return null
        val sealed = file.readFully()
        require(sealed.size in 29..65536)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, 12))
        return cipher.doFinal(sealed, 12, sealed.size - 12).decodeToString()
    }
    fun save(value: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        check(cipher.iv.size == 12)
        val bytes = cipher.iv + cipher.doFinal(value.toByteArray())
        val output = file.startWrite()
        try {
            output.write(bytes)
            file.finishWrite(output)
        } catch (e: Exception) {
            file.failWrite(output)
            throw e
        }
    }
    fun clear() {
        file.delete()
        store().deleteEntry(alias)
    }
}
