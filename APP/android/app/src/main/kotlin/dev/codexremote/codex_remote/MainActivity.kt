package dev.codexremote.codex_remote

import android.app.Activity
import android.content.Intent
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// 网络及权限判断仍在 Dart/主机端；原生层只负责将已读取的原文件写到用户选择的位置。
class MainActivity : FlutterActivity() {
    private val saveRequest = 4101
    private var pendingResult: MethodChannel.Result? = null
    private var pendingBytes: ByteArray? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.codexremote/attachments")
            .setMethodCallHandler { call, result ->
                if (call.method != "save") {
                    result.notImplemented()
                } else if (pendingResult != null) {
                    result.error("BUSY", "请先完成当前附件的保存。", null)
                } else {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    val mime = call.argument<String>("mime")
                    if (bytes == null || bytes.size > 20 * 1024 * 1024 ||
                        name.isNullOrBlank() || name.any { it == '/' || it == '\\' || it.isISOControl() }) {
                        result.error("INVALID_FILE", "附件内容、大小或文件名无效。", null)
                    } else {
                        // ACTION_CREATE_DOCUMENT 创建新文档，由系统处理重名，避免覆盖用户已有文件。
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mime ?: "application/octet-stream"
                            putExtra(Intent.EXTRA_TITLE, name)
                        }
                        pendingResult = result
                        pendingBytes = bytes
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, saveRequest)
                        } catch (error: Exception) {
                            pendingResult = null
                            pendingBytes = null
                            result.error("SAVE_UNAVAILABLE", "系统保存选择器无法打开。", null)
                        }
                    }
                }
            }
    }

    @Deprecated("兼容 FlutterActivity 的结果转发接口")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != saveRequest) return
        val reply = pendingResult ?: return
        val bytes = pendingBytes
        pendingBytes = null
        val destination = data?.data
        if (resultCode != Activity.RESULT_OK || destination == null || bytes == null) {
            pendingResult = null
            reply.success(false)
            return
        }
        // 文件写入移到后台线程，系统选择器返回后不阻塞 Flutter 的触摸和渲染。
        Thread {
            try {
                val output = contentResolver.openOutputStream(destination, "wt")
                    ?: throw java.io.IOException("无法打开保存位置")
                output.use { it.write(bytes) }
                runOnUiThread {
                    if (pendingResult === reply) {
                        pendingResult = null
                        reply.success(true)
                    }
                }
            } catch (error: Exception) {
                // 此 URI 是本次新建的文档；失败时尽力移除半成品，绝不删除已有文件。
                try { DocumentsContract.deleteDocument(contentResolver, destination) } catch (_: Exception) { }
                runOnUiThread {
                    if (pendingResult === reply) {
                        pendingResult = null
                        reply.error("SAVE_FAILED", "文件保存失败，请更换位置后重试。", null)
                    }
                }
            }
        }.start()
    }

    override fun onDestroy() {
        // 页面进程被销毁时释放内存和等待中的回调，避免旧保存结果回到新页面。
        pendingBytes = null
        pendingResult?.error("SAVE_CANCELLED", "保存已中止，请重新下载。", null)
        pendingResult = null
        super.onDestroy()
    }
}
