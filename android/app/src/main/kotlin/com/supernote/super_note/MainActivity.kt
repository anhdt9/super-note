package com.supernote.super_note

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import kotlin.concurrent.thread

/** Nhận nội dung chia sẻ từ app khác và chọn file, giữ nguyên tên gốc. */
class MainActivity : FlutterActivity() {
    private var pending: Intent? = null
    private var picking: MethodChannel.Result? = null
    private var gallery: Gallery? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Mở lại từ danh sách app gần đây thì intent cũ không được tính lần nữa.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) remember(intent)
        val media = Gallery(this, ::copy).also { gallery = it }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "super_note/gallery").setMethodCallHandler(media)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "super_note/share")
            .setMethodCallHandler { call, result ->
                if (call.method == "pick") return@setMethodCallHandler pick(call.arguments(), result)
                if (call.method != "take") return@setMethodCallHandler result.notImplemented()
                val shared = pending ?: return@setMethodCallHandler result.success(null)
                pending = null
                answer(result) { read(shared) }
            }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        if (gallery?.onPermissions(requestCode) != true) {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        }
    }

    override fun onDestroy() {
        gallery?.close()
        super.onDestroy()
    }

    private fun answer(result: MethodChannel.Result, work: () -> Any?) {
        thread {
            val data = runCatching(work)
            runOnUiThread {
                data.fold({ result.success(it) }, { result.error("file", it.message, null) })
            }
        }
    }

    /** Bộ chọn ảnh của Android đổi tên file thành dãy số, nên dùng bộ chọn tài liệu. */
    private fun pick(types: List<String>?, result: MethodChannel.Result) {
        picking?.success(emptyList<Any>())
        picking = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        if (!types.isNullOrEmpty()) intent.putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
        try {
            startActivityForResult(intent, PICK)
        } catch (e: ActivityNotFoundException) {
            picking = null
            result.error("file", "Máy không có ứng dụng chọn tệp", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK) return super.onActivityResult(requestCode, resultCode, data)
        val result = picking ?: return
        picking = null
        val clip = data?.clipData
        val uris = when {
            resultCode != RESULT_OK -> emptyList()
            clip != null -> (0 until clip.itemCount).map { clip.getItemAt(it).uri }
            else -> listOfNotNull(data?.data)
        }
        answer(result) { uris.map(::copy) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        remember(intent)
    }

    private fun remember(intent: Intent?) {
        if (intent?.action == Intent.ACTION_SEND || intent?.action == Intent.ACTION_SEND_MULTIPLE) {
            pending = intent
        }
    }

    private fun read(intent: Intent): Map<String, Any?> {
        val uris = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
        }
        return mapOf(
            "text" to intent.getStringExtra(Intent.EXTRA_TEXT),
            // Chỉ nhận content://, để app khác không lừa đọc file riêng của app này.
            "files" to uris.filter { it.scheme == "content" && it.authority?.startsWith(packageName) != true }
                .map(::copy),
        )
    }

    private fun copy(uri: Uri): Map<String, String?> {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "tep"
        val target = File(cacheDir, "super_note_files/shared/${UUID.randomUUID()}")
        target.parentFile?.mkdirs()
        contentResolver.openInputStream(uri).use { input ->
            requireNotNull(input) { "Không đọc được file được chia sẻ" }
            target.outputStream().use { input.copyTo(it) }
        }
        return mapOf("path" to target.path, "name" to name, "mime" to contentResolver.getType(uri))
    }

    private companion object {
        const val PICK = 7301
    }
}
