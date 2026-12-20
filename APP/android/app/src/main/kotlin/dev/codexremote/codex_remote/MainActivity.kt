package dev.codexremote.codex_remote

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import java.io.File
import java.util.UUID
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// 网络及会话权限判断仍在 Dart/主机端；原生层处理窗口适配和系统文件操作。
class MainActivity : FlutterActivity() {
    private val saveRequest = 4101
    private var pendingResult: MethodChannel.Result? = null
    private var pendingBytes: ByteArray? = null
    private var pendingFile: File? = null
    private val pickRequest = 4102
    private var pendingPickerResult: MethodChannel.Result? = null
    private var pickingImages = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return

        // Android 11 起 FlutterView 会在输入法动画结束时重放起始阶段缓存的窗口边距。
        // 输入法首次加载期间若又修正了面板高度，缓存值可能已过期，导致输入栏停在半途。
        // 只监听父容器并继续向下分发，保留 FlutterView 自己的逐帧动画和焦点处理。
        val content = findViewById<View>(android.R.id.content) ?: return
        content.setWindowInsetsAnimationCallback(object : WindowInsetsAnimation.Callback(
            WindowInsetsAnimation.Callback.DISPATCH_MODE_CONTINUE_ON_SUBTREE
        ) {
            override fun onProgress(
                insets: WindowInsets,
                runningAnimations: MutableList<WindowInsetsAnimation>
            ): WindowInsets = insets

            override fun onEnd(animation: WindowInsetsAnimation) {
                if (animation.typeMask and WindowInsets.Type.ime() != 0) {
                    // 请求下一次布局按系统最新状态重新分发，收起或快速重开时也不沿用旧高度。
                    content.requestApplyInsets()
                }
            }
        })
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 相机权限被永久拒绝时，扫码页可以直接打开本应用的系统权限设置。
        // 这里只导航到设置页，实际授权仍由用户在 Android 系统界面决定。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.codexremote/connection")
            .setMethodCallHandler { call, result ->
                if (call.method != "openAppSettings") {
                    result.notImplemented()
                } else {
                    try {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")))
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("SETTINGS_UNAVAILABLE", "无法打开权限设置，请在系统设置中允许相机权限。", null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.codexremote/attachments")
            .setMethodCallHandler { call, result ->
                if (call.method == "pick") {
                    if (pendingPickerResult != null || pendingResult != null) {
                        result.error("BUSY", "请先完成当前文件选择或保存。", null)
                        return@setMethodCallHandler
                    }
                    pickingImages = call.argument<Boolean>("images") == true
                    val intent = if (pickingImages && Build.VERSION.SDK_INT >= 33) {
                        Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                            type = "image/*"
                            putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, minOf(8, MediaStore.getPickImagesMaxLimit()))
                        }
                    } else {
                        Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = if (pickingImages) "image/*" else "*/*"
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        }
                    }
                    pendingPickerResult = result
                    try {
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, pickRequest)
                    } catch (_: Exception) {
                        pendingPickerResult = null
                        result.error("PICK_UNAVAILABLE", "系统文件选择器无法打开。", null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method == "createDownload") {
                    // 仅返回本应用私有目录中的随机缓存文件，不接受 Dart 指定任意目标。
                    val root = File(cacheDir, "chat-downloads").apply { mkdirs() }
                    result.success(File(root, "${UUID.randomUUID()}.part").path)
                    return@setMethodCallHandler
                }
                if (call.method == "releaseDownload") {
                    val file = call.argument<String>("path")?.let { File(it).canonicalFile }
                    val root = File(cacheDir, "chat-downloads").canonicalFile
                    if (file?.parentFile == root) file?.delete()
                    result.success(null)
                    return@setMethodCallHandler
                }
                if (call.method == "releasePicked") {
                    // 只删除本应用创建的直接缓存文件，手机传入的任意其他路径均忽略。
                    val root = File(cacheDir, "chat-attachments").canonicalFile
                    call.argument<List<String>>("paths")?.forEach { path ->
                        try {
                            val file = File(path).canonicalFile
                            if (file.parentFile == root && file.isFile) file.delete()
                        } catch (_: Exception) { }
                    }
                    result.success(null)
                    return@setMethodCallHandler
                }
                if (call.method != "save") {
                    result.notImplemented()
                } else if (pendingResult != null || pendingPickerResult != null) {
                    result.error("BUSY", "请先完成当前附件的保存。", null)
                } else {
                    val bytes = call.argument<ByteArray>("bytes")
                    val cached = call.argument<String>("path")?.let { File(it).canonicalFile }
                    val validCache = cached != null && cached.parentFile == File(cacheDir, "chat-downloads").canonicalFile && cached.isFile
                    val name = call.argument<String>("name")
                    val mime = call.argument<String>("mime")
                    if ((bytes == null && !validCache) || (bytes != null && cached != null) ||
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
                        pendingFile = cached
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, saveRequest)
                        } catch (error: Exception) {
                            pendingResult = null
                            pendingBytes = null
                            pendingFile = null
                            result.error("SAVE_UNAVAILABLE", "系统保存选择器无法打开。", null)
                        }
                    }
                }
            }
    }

    @Deprecated("兼容 FlutterActivity 的结果转发接口")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == pickRequest) {
            val reply = pendingPickerResult ?: return
            if (resultCode != Activity.RESULT_OK || data == null) {
                pendingPickerResult = null
                reply.success(emptyList<Any>())
                return
            }
            val uris = mutableListOf<Uri>()
            data.clipData?.let { clip -> for (index in 0 until clip.itemCount) uris.add(clip.getItemAt(index).uri) }
            if (uris.isEmpty()) data.data?.let { uris.add(it) }
            val imagesOnly = pickingImages
            // 立即复制授权 URI，草稿恢复不依赖系统选择器的临时 URI 授权是否仍有效。
            Thread {
                val copies = mutableListOf<File>()
                try {
                    require(uris.size <= 8) { "一次最多选择 8 个附件。" }
                    val root = File(cacheDir, "chat-attachments").apply { mkdirs() }
                    val files = uris.distinct().map { uri ->
                        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
                        var name = if (imagesOnly) "图片" else "附件"
                        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                            if (cursor.moveToFirst()) {
                                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                                if (nameIndex >= 0) name = cursor.getString(nameIndex) ?: name
                            }
                        }
                        val image = mime in setOf("image/png", "image/jpeg", "image/webp", "image/gif") ||
                            name.substringAfterLast('.', "").lowercase() in setOf("png", "jpg", "jpeg", "gif", "webp")
                        require(!imagesOnly || image) { "请选择 PNG、JPEG、GIF 或 WebP 图片。" }
                        // 保留可读名称，移除路径字符；真实缓存路径始终由 UUID 生成。
                        name = name.map { if (it.isISOControl() || it in "/\\:*?\"<>|") '_' else it }.joinToString("").trim()
                        if (name.isBlank() || name == "." || name == "..") name = "附件"
                        require(name.toByteArray(Charsets.UTF_8).size <= 200) { "附件文件名过长，请重命名后选择。" }
                        val file = File(root, "${UUID.randomUUID()}.bin")
                        copies.add(file)
                        val input = contentResolver.openInputStream(uri) ?: throw java.io.IOException("无法读取附件")
                        var size = 0L
                        input.use { source -> file.outputStream().use { output ->
                            val buffer = ByteArray(64 * 1024)
                            while (true) {
                                val read = source.read(buffer)
                                if (read < 0) break
                                size += read
                                output.write(buffer, 0, read)
                            }
                        } }
                        mapOf("path" to file.path, "name" to name, "size" to size, "mime" to mime, "image" to image)
                    }
                    runOnUiThread {
                        if (pendingPickerResult === reply) {
                            pendingPickerResult = null
                            reply.success(files)
                        } else copies.forEach { it.delete() }
                    }
                } catch (error: Exception) {
                    copies.forEach { it.delete() }
                    runOnUiThread {
                        if (pendingPickerResult === reply) {
                            pendingPickerResult = null
                            reply.error("PICK_FAILED", if (error is IllegalArgumentException) error.message else "无法读取所选文件，请重试。", null)
                        }
                    }
                }
            }.start()
            return
        }
        if (requestCode != saveRequest) return
        val reply = pendingResult ?: return
        val bytes = pendingBytes
        val cached = pendingFile
        pendingBytes = null
        pendingFile = null
        val destination = data?.data
        if (resultCode != Activity.RESULT_OK || destination == null || (bytes == null && cached == null)) {
            pendingResult = null
            reply.success(false)
            return
        }
        // 文件写入移到后台线程，系统选择器返回后不阻塞 Flutter 的触摸和渲染。
        Thread {
            try {
                val output = contentResolver.openOutputStream(destination, "wt")
                    ?: throw java.io.IOException("无法打开保存位置")
                // 大文件只从私有缓存分块复制到系统文档 URI，不经平台通道传递大数组。
                output.use { destinationStream ->
                    if (cached != null) cached.inputStream().use { it.copyTo(destinationStream, 64 * 1024) }
                    else destinationStream.write(bytes!!)
                }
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
        pendingFile = null
        pendingResult?.error("SAVE_CANCELLED", "保存已中止，请重新下载。", null)
        pendingResult = null
        pendingPickerResult?.error("PICK_CANCELLED", "文件选择已取消，请重新选择。", null)
        pendingPickerResult = null
        super.onDestroy()
    }
}
