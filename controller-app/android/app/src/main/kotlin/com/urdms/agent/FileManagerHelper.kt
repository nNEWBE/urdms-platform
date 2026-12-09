package com.urdms.agent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Environment
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.asRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.URLEncoder
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/**
 * Remote file browser and HTTP-staged transfer helpers for Android Device mode.
 */
object FileManagerHelper {
    private const val MAX_BYTES = 100L * 1024 * 1024
    private const val MAX_ENTRIES = 500
    private val http = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(120, TimeUnit.SECONDS)
        .writeTimeout(120, TimeUnit.SECONDS)
        .build()

    fun hasStorageAccess(ctx: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            ctx.checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED &&
                ctx.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun listFiles(ctx: Context, rawPath: String?): Pair<Boolean, String> {
        val granted = hasStorageAccess(ctx)
        if (rawPath.isNullOrBlank()) {
            return true to rootsJson(ctx, granted).toString()
        }
        val dir = File(rawPath.trim()).canonicalFile
        if (!dir.exists()) return false to "Folder does not exist: ${dir.absolutePath}"
        if (!dir.isDirectory) return false to "Not a folder: ${dir.absolutePath}"

        val children = dir.listFiles()
            ?: return false to (if (granted) "Cannot read folder: ${dir.absolutePath}" else "Storage permission needed to read ${dir.absolutePath}. Grant All Files Access in Device mode on the phone.")

        val sorted = children.sortedWith(compareBy<File>({ !it.isDirectory }, { it.name.lowercase() }))
        val truncated = sorted.size > MAX_ENTRIES
        val arr = JSONArray()
        for (f in sorted.take(MAX_ENTRIES)) {
            arr.put(
                JSONObject()
                    .put("name", f.name.ifEmpty { f.absolutePath })
                    .put("path", f.absolutePath)
                    .put("isDir", f.isDirectory)
                    .put("size", if (f.isDirectory) 0L else f.length())
                    .put("modifiedAt", f.lastModified())
            )
        }
        val extRoot = runCatching { Environment.getExternalStorageDirectory().canonicalPath }.getOrNull()
        val parentPath = when {
            dir.absolutePath == extRoot || dir.parentFile == null -> ""
            else -> dir.parentFile?.absolutePath ?: ""
        }
        return true to JSONObject()
            .put("path", dir.absolutePath)
            .put("parent", parentPath)
            .put("truncated", truncated)
            .put("storageAccessGranted", granted)
            .put("entries", arr)
            .toString()
    }

    private fun rootsJson(ctx: Context, granted: Boolean): JSONObject {
        val arr = JSONArray()
        val seen = HashSet<String>()
        fun addRoot(label: String, dir: File?) {
            if (dir == null || !dir.exists() || !dir.isDirectory) return
            val path = runCatching { dir.canonicalPath }.getOrDefault(dir.absolutePath)
            if (!seen.add(path)) return
            arr.put(
                JSONObject()
                    .put("name", label)
                    .put("path", path)
                    .put("isDir", true)
                    .put("size", 0L)
                    .put("modifiedAt", dir.lastModified())
            )
        }
        addRoot("Internal storage", runCatching { Environment.getExternalStorageDirectory() }.getOrNull())
        addRoot("Downloads", runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS) }.getOrNull())
        addRoot("Documents", runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS) }.getOrNull())
        addRoot("Pictures", runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES) }.getOrNull())
        addRoot("DCIM", runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM) }.getOrNull())
        addRoot("App files", ctx.getExternalFilesDir(null) ?: ctx.filesDir)

        return JSONObject()
            .put("path", "")
            .put("parent", JSONObject.NULL)
            .put("storageAccessGranted", granted)
            .put("entries", arr)
    }

    fun mkdir(rawPath: String): Pair<Boolean, String> {
        if (rawPath.isBlank()) return false to "Folder path is required"
        val dir = File(rawPath.trim()).canonicalFile
        if (!dir.exists() && !dir.mkdirs()) {
            return false to "Could not create folder: ${dir.absolutePath}"
        }
        return true to JSONObject().put("path", dir.absolutePath).put("created", true).toString()
    }

    fun deleteFile(rawPath: String): Pair<Boolean, String> {
        if (rawPath.isBlank()) return false to "Path is required"
        val target = File(rawPath.trim()).canonicalFile
        val path = target.absolutePath
        val extRoot = runCatching { Environment.getExternalStorageDirectory().canonicalPath }.getOrNull()
        if (path == "/" || path == "/system" || path == "/data" || path == "/storage"
            || path == "/storage/emulated" || path == extRoot
        ) {
            return false to "Refusing to delete protected root: $path"
        }
        if (!target.exists()) return false to "Path does not exist: $path"
        val ok = if (target.isDirectory) target.deleteRecursively() else target.delete()
        return if (ok) true to "Deleted ${target.name}" else false to "Could not delete ${target.name} (check storage permissions)"
    }

    fun pullFile(ctx: Context, transferId: String, rawPath: String): Pair<Boolean, String> {
        val server = Prefs.server(ctx)?.trimEnd('/') ?: return false to "Agent not paired"
        val token = Prefs.token(ctx) ?: return false to "Missing device token"
        val file = File(rawPath.trim()).canonicalFile
        if (!file.isFile || !file.canRead()) return false to "Cannot read file: ${file.absolutePath}"
        if (file.length() > MAX_BYTES) return false to "File exceeds 100 MB limit"

        val sha = sha256(file)
        val url = "$server/api/agents/transfers/${URLEncoder.encode(transferId, "UTF-8")}" +
            "?token=${URLEncoder.encode(token, "UTF-8")}&name=${URLEncoder.encode(file.name, "UTF-8")}"
        val req = Request.Builder()
            .url(url)
            .header("X-Filename", file.name)
            .post(file.asRequestBody("application/octet-stream".toMediaType()))
            .build()
        http.newCall(req).execute().use { res ->
            if (!res.isSuccessful) {
                return false to "Transfer failed: HTTP ${res.code} ${res.body?.string() ?: ""}".trim()
            }
        }
        return true to JSONObject()
            .put("transferId", transferId)
            .put("name", file.name)
            .put("size", file.length())
            .put("sha256", sha)
            .toString()
    }

    fun uploadFile(ctx: Context, transferId: String, targetDir: String, rawFilename: String, expectedSha: String): Pair<Boolean, String> {
        val server = Prefs.server(ctx)?.trimEnd('/') ?: return false to "Agent not paired"
        val token = Prefs.token(ctx) ?: return false to "Missing device token"
        val name = rawFilename.trim()
        if (name.isEmpty() || name.contains('/') || name.contains('\\') || name.contains("..") || name.contains('\u0000')) {
            return false to "Invalid filename"
        }
        val dir = File(targetDir.trim()).canonicalFile
        if (!dir.isDirectory) return false to "Target directory does not exist: ${dir.absolutePath}"

        val url = "$server/api/agents/transfers/${URLEncoder.encode(transferId, "UTF-8")}?token=${URLEncoder.encode(token, "UTF-8")}"
        val tmp = File(dir, ".urdms-upload-${System.currentTimeMillis()}.part")
        try {
            val req = Request.Builder().url(url).get().build()
            http.newCall(req).execute().use { res ->
                if (!res.isSuccessful) return false to "Download from server failed: HTTP ${res.code}"
                val body = res.body ?: return false to "Empty transfer response"
                body.byteStream().use { input ->
                    FileOutputStream(tmp).use { out -> input.copyTo(out) }
                }
            }
            val sha = sha256(tmp)
            if (expectedSha.isNotBlank() && !sha.equals(expectedSha, ignoreCase = true)) {
                return false to "SHA-256 checksum mismatch"
            }
            val dest = File(dir, name).canonicalFile
            if (dest.parentFile != dir) return false to "Invalid destination path"
            if (dest.exists()) dest.delete()
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
            return true to JSONObject()
                .put("path", dest.absolutePath)
                .put("name", name)
                .put("size", dest.length())
                .put("sha256", sha)
                .toString()
        } catch (e: Exception) {
            return false to (e.message ?: e.toString())
        } finally {
            runCatching { if (tmp.exists()) tmp.delete() }
        }
    }

    private fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        DigestInputStream(FileInputStream(file), md).use { din ->
            val buf = ByteArray(16 * 1024)
            while (din.read(buf) >= 0) { /* digest */ }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }
}
