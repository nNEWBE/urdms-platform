package com.urdms.urdms_controller

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Android side of student file sharing: saves received files into Downloads (MediaStore), opens them,
 * and receives files other apps share into URDMS through the system share sheet.
 */
class ShareBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "urdms/share")
    private val pending = mutableListOf<Map<String, Any>>()

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "saveToDownloads" -> result.success(save(call.argument<String>("path")!!, call.argument<String>("name")!!))
                    "openFile" -> { open(call.argument<String>("uri")!!); result.success(null) }
                    "takeShared" -> synchronized(pending) {
                        result.success(ArrayList(pending))
                        pending.clear()
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("share", e.message, null)
            }
        }
    }

    private fun mime(name: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
    }

    private fun save(path: String, name: String): String {
        val src = File(path)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mime(name))
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/URDMS")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = activity.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: throw Exception("Cannot create the file in Downloads")
            resolver.openOutputStream(uri)!!.use { out -> src.inputStream().use { it.copyTo(out, 1 shl 20) } }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri.toString()
        }
        // Android 9 and older: the app's own external folder (no storage permission needed).
        val dir = File(activity.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "URDMS").apply { mkdirs() }
        var dest = File(dir, name)
        var n = 1
        while (dest.exists()) { dest = File(dir, "${name.substringBeforeLast('.')} ($n).${name.substringAfterLast('.', "")}"); n++ }
        src.copyTo(dest)
        return Uri.fromFile(dest).toString()
    }

    private fun open(uri: String) {
        val u = Uri.parse(uri)
        val type = activity.contentResolver.getType(u) ?: mime(uri)
        val i = Intent(Intent.ACTION_VIEW).setDataAndType(u, type)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(Intent.createChooser(i, "Open with").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** Called from MainActivity for the launch intent and for every new one (share sheet while the app is open). */
    fun handleIntent(intent: Intent?) {
        if (intent == null) return
        val uris = ArrayList<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> @Suppress("DEPRECATION") (intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))?.let { uris.add(it) }
            Intent.ACTION_SEND_MULTIPLE -> @Suppress("DEPRECATION") intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
            else -> return
        }
        if (uris.isEmpty()) return
        intent.action = null // handled: do not re-import on rotation
        Thread {
            val dir = File(activity.cacheDir, "incoming").apply { mkdirs() }
            for (u in uris) {
                try {
                    var name = "shared_file"
                    activity.contentResolver.query(u, null, null, null, null)?.use { c ->
                        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0 && c.moveToFirst()) name = c.getString(idx)
                    }
                    val f = File(dir, "${System.nanoTime()}_$name")
                    activity.contentResolver.openInputStream(u)!!.use { i -> f.outputStream().use { o -> i.copyTo(o, 1 shl 20) } }
                    synchronized(pending) { pending.add(mapOf("path" to f.absolutePath, "name" to name, "size" to f.length())) }
                } catch (_: Exception) { }
            }
            activity.runOnUiThread { channel.invokeMethod("onShared", null) }
        }.start()
    }
}
