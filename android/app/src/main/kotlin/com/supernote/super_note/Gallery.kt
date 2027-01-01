package com.supernote.super_note

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.MediaStore.Files.FileColumns
import android.provider.Settings
import android.util.Size
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.math.max

/** Đọc ảnh và video trong máy cho bảng đính kèm. Chỉ đọc, không sửa hay xóa. */
class Gallery(
    private val activity: Activity,
    private val copy: (Uri) -> Map<String, String?>,
) : MethodChannel.MethodCallHandler {
    private var asking: MethodChannel.Result? = null
    private val resolver = activity.contentResolver

    /** Ảnh vừa hiện ra được đọc trước, nên việc tới sau làm trước. */
    private val workers = ThreadPoolExecutor(4, 4, 10, TimeUnit.SECONDS,
        object : LinkedBlockingDeque<Runnable>() {
            override fun offer(e: Runnable) = offerFirst(e)
        })

    private val permissions: Array<String> = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES,
            Manifest.permission.READ_MEDIA_VIDEO,
            Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
        )
        Build.VERSION.SDK_INT >= 33 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "access" -> result.success(access())
            "request" -> {
                asking?.success(access())
                asking = result
                activity.requestPermissions(permissions, ASK)
            }
            "settings" -> {
                activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", activity.packageName, null)))
                result.success(null)
            }
            "list" -> work(result) {
                list(call.argument<String>("album"), call.argument<Int>("offset")!!, call.argument<Int>("limit")!!)
            }
            "albums" -> work(result) { albums() }
            "thumb" -> work(result) { thumb(uri(call), call.argument<Int>("size")!!) }
            "image" -> work(result) { image(uri(call), call.argument<Int>("size")!!) }
            "open" -> work(result) { call.arguments<List<String>>()!!.map { open(checked(it)) } }
            else -> result.notImplemented()
        }
    }

    private fun uri(call: MethodCall) = checked(call.argument<String>("uri")!!)

    private fun checked(text: String): Uri = Uri.parse(text).also {
        require(it.scheme == "content" && it.authority == MediaStore.AUTHORITY) { "Địa chỉ ảnh không hợp lệ" }
    }

    private fun work(result: MethodChannel.Result, job: () -> Any?) = workers.execute {
        val data = runCatching(job)
        activity.runOnUiThread {
            data.fold({ result.success(it) }, { result.error("gallery", it.message, null) })
        }
    }

    private fun granted(name: String) =
        activity.checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED

    private fun access(): String = when {
        permissions.take(2).all(::granted) -> "full"
        // Android 14 cho phép chỉ chọn vài ảnh.
        permissions.any(::granted) -> "partial"
        else -> "none"
    }

    fun onPermissions(code: Int): Boolean {
        if (code != ASK) return false
        val now = access()
        // Bị từ chối hẳn thì Android không hỏi nữa, phải vào Cài đặt.
        val blocked = now == "none" && !activity.shouldShowRequestPermissionRationale(permissions[0])
        asking?.success(if (blocked) "blocked" else now)
        asking = null
        return true
    }

    private val files: Uri = MediaStore.Files.getContentUri("external")
    private val visual = "${FileColumns.MEDIA_TYPE} IN (${FileColumns.MEDIA_TYPE_IMAGE},${FileColumns.MEDIA_TYPE_VIDEO})"
    private val order = "${FileColumns.DATE_ADDED} DESC, ${FileColumns._ID} DESC"

    private fun list(album: String?, offset: Int, limit: Int): List<Map<String, Any?>> {
        val columns = arrayOf(FileColumns._ID, FileColumns.MEDIA_TYPE, FileColumns.DISPLAY_NAME, FileColumns.SIZE,
            FileColumns.MIME_TYPE, FileColumns.DATE_ADDED, "duration", FileColumns.DATA)
        val where = if (album == null) visual else "$visual AND bucket_id = ?"
        val found = mutableListOf<Map<String, Any?>>()
        resolver.query(files, columns, where, album?.let { arrayOf(it) }, order)?.use {
            if (!it.moveToPosition(offset)) return found
            do {
                val video = it.getInt(1) == FileColumns.MEDIA_TYPE_VIDEO
                val base = if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                found += mapOf(
                    "uri" to ContentUris.withAppendedId(base, it.getLong(0)).toString(),
                    "video" to video,
                    "name" to (it.getString(2) ?: "tep"),
                    "size" to it.getLong(3),
                    "mime" to it.getString(4),
                    "at" to it.getLong(5) * 1000,
                    "ms" to if (video) it.getLong(6) else null,
                    "path" to it.getString(7),
                )
            } while (found.size < limit && it.moveToNext())
        }
        return found
    }

    private fun albums(): List<Map<String, Any?>> {
        val names = linkedMapOf<String, String>()
        val counts = mutableMapOf<String, Int>()
        resolver.query(files, arrayOf("bucket_id", "bucket_display_name"), visual, null, order)?.use {
            while (it.moveToNext()) {
                val id = it.getString(0) ?: continue
                names.getOrPut(id) { it.getString(1) ?: "Khác" }
                counts[id] = (counts[id] ?: 0) + 1
            }
        }
        return names.map { (id, name) -> mapOf("id" to id, "name" to name, "count" to counts[id]) }
    }

    private fun jpeg(bitmap: Bitmap, quality: Int): ByteArray =
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()

    @Suppress("DEPRECATION")
    private fun thumb(uri: Uri, size: Int): ByteArray? {
        val bitmap = if (Build.VERSION.SDK_INT >= 29) {
            resolver.loadThumbnail(uri, Size(size, size), null)
        } else {
            val id = ContentUris.parseId(uri)
            if ("video" in uri.pathSegments) {
                MediaStore.Video.Thumbnails.getThumbnail(resolver, id, MediaStore.Video.Thumbnails.MINI_KIND, null)
            } else {
                MediaStore.Images.Thumbnails.getThumbnail(resolver, id, MediaStore.Images.Thumbnails.MINI_KIND, null)
            }
        } ?: return null
        return jpeg(bitmap, 82)
    }

    /** Ảnh vừa màn hình để xem trước; ảnh gửi đi vẫn là file gốc. */
    private fun image(uri: Uri, size: Int): ByteArray? {
        if (Build.VERSION.SDK_INT < 28) return resolver.openInputStream(uri)?.use { it.readBytes() }
        val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val longest = max(info.size.width, info.size.height)
            if (longest > size) {
                decoder.setTargetSize(max(1, info.size.width * size / longest), max(1, info.size.height * size / longest))
            }
        }
        return jpeg(bitmap, 92)
    }

    /** Đọc thẳng file gốc nếu được; không thì chép ra bản tạm. */
    private fun open(uri: Uri): Map<String, Any?> {
        resolver.query(uri, arrayOf(FileColumns.DATA, FileColumns.DISPLAY_NAME, FileColumns.MIME_TYPE), null, null, null)?.use {
            if (it.moveToFirst()) {
                val path = it.getString(0)
                if (path != null && runCatching { File(path).inputStream().use { s -> s.read() } }.isSuccess) {
                    return mapOf("path" to path, "name" to (it.getString(1) ?: File(path).name), "mime" to it.getString(2), "temp" to false)
                }
            }
        }
        return copy(uri) + mapOf("temp" to true)
    }

    fun close() = workers.shutdownNow()

    private companion object {
        const val ASK = 7302
    }
}
