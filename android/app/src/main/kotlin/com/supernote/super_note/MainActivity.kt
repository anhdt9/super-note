package com.supernote.super_note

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

/** Nhận nội dung từ nút Chia sẻ của app khác và chuyển cho Flutter. */
class MainActivity : FlutterActivity() {
    private var pending: Intent? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Mở lại từ danh sách app gần đây thì intent cũ không được tính lần nữa.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) remember(intent)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "super_note/share")
            .setMethodCallHandler { call, result ->
                if (call.method != "take") return@setMethodCallHandler result.notImplemented()
                val shared = pending ?: return@setMethodCallHandler result.success(null)
                pending = null
                thread {
                    val data = runCatching { read(shared) }
                    runOnUiThread {
                        data.fold(
                            { result.success(it) },
                            { result.error("share", it.message, null) },
                        )
                    }
                }
            }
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
}
