package org.twopchat.twopchat_preview

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

internal class AttachmentFiles(private val activity: Activity, messenger: BinaryMessenger) : AutoCloseable {
    private val channel = MethodChannel(messenger, "2pchat/preview_attachment_files")
    private val reader = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var copying = false
    private var several = false
    private var maxFile = MAX_FILE
    private var mimeType = "*/*"
    private var saving: File? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "choose" -> choose(result, copy = false)
                // Large files: a private copy on the way in, a stream on the way out.
                "chooseFile" -> choose(result, copy = true)
                // A backup of a profile may be larger than any file of a message.
                "chooseBackup" -> {
                    mimeType = "*/*"
                    choose(result, copy = true, limit = Long.MAX_VALUE)
                }
                "chooseImage" -> chooseImage(result)
                "chooseFiles" -> {
                    mimeType = call.argument<String>("mimeType") ?: "*/*"
                    choose(result, copy = true, many = true)
                }
                "chooseStickerSources" -> chooseSourceMedia(result, gifOnly = false)
                "chooseGifSources" -> chooseGifs(result)
                "chooseMedia" -> chooseMedia(
                    result,
                    call.argument<String>("mimeType") ?: "image/*",
                )
                "saveFile" -> save(call.argument<String>("path") ?: "", call.argument<String>("name") ?: "file", result)
                else -> result.notImplemented()
            }
        }
    }

    private fun chooseImage(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("attachment", "A photo is already being selected", null)
            return
        }
        pending = result
        copying = true
        maxFile = MAX_FILE
        several = false
        val intent = if (android.os.Build.VERSION.SDK_INT >= 33) {
            // Android's dedicated photo-only picker (not the generic Files UI).
            Intent("android.provider.action.PICK_IMAGES").apply {
                type = "image/*"
            }
        } else {
            // Open a gallery app on Android versions without the built-in Photo Picker.
            Intent(Intent.ACTION_PICK).apply {
                type = "image/*"
                data = android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, OPEN_ATTACHMENT)
        } catch (_: RuntimeException) {
            pending = null
            result.error("attachment", "Could not open the photo picker", null)
        }
    }

    fun onPhotoPickerResult(uri: Uri?) {
        if (pending == null) return
        if (uri == null) {
            finish { it.success(null) }
            return
        }
        reader.execute {
            try {
                val file = copy(uri)
                activity.runOnUiThread { finish { it.success(file) } }
            } catch (_: AttachmentSizeException) {
                activity.runOnUiThread {
                    finish { it.error("attachmentSize", "Photo is outside the supported size range", null) }
                }
            } catch (_: Exception) {
                activity.runOnUiThread {
                    finish { it.error("attachment", "Could not read the selected photo", null) }
                }
            }
        }
    }

    private fun chooseMedia(result: MethodChannel.Result, selectedMimeType: String) {
        if (pending != null) {
            result.error("attachment", "Media is already being selected", null)
            return
        }
        pending = result
        copying = true
        maxFile = MAX_FILE
        several = true
        val usePhotoPicker = android.os.Build.VERSION.SDK_INT >= 33 &&
            selectedMimeType == "image/*"
        val intent = if (usePhotoPicker) {
            Intent("android.provider.action.PICK_IMAGES").apply {
                type = selectedMimeType
                putExtra("android.provider.extra.PICK_IMAGES_MAX", 30)
            }
        } else {
            Intent(Intent.ACTION_GET_CONTENT).apply {
                type = selectedMimeType
                addCategory(Intent.CATEGORY_OPENABLE)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, OPEN_ATTACHMENT)
        } catch (_: RuntimeException) {
            pending = null
            result.error("attachment", "Could not open the media picker", null)
        }
    }

    private fun chooseSourceMedia(result: MethodChannel.Result, gifOnly: Boolean) {
        if (pending != null) {
            result.error("attachment", "Media is already being selected", null)
            return
        }
        pending = result
        copying = true
        maxFile = MAX_FILE
        several = true
        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                if (gifOnly) arrayOf("image/gif", "video/*")
                else arrayOf("image/*", "video/*"),
            )
            addCategory(Intent.CATEGORY_OPENABLE)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, OPEN_ATTACHMENT)
        } catch (_: RuntimeException) {
            pending = null
            result.error("attachment", "Could not open the sticker media picker", null)
        }
    }

    private fun chooseGifs(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("attachment", "Media is already being selected", null)
            return
        }
        pending = result
        copying = true
        maxFile = MAX_FILE
        several = true
        val intent = Intent(Intent.ACTION_PICK).apply {
            setDataAndType(
                android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                "image/gif",
            )
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, OPEN_ATTACHMENT)
        } catch (_: RuntimeException) {
            pending = null
            result.error("attachment", "Could not open the GIF gallery", null)
        }
    }

    private fun choose(result: MethodChannel.Result, copy: Boolean, many: Boolean = false, limit: Long = MAX_FILE) {
        if (pending != null) {
            result.error("attachment", "A document is already being selected", null)
            return
        }
        pending = result
        copying = copy
        maxFile = limit
        several = many
        val selectedMimeType = mimeType
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            type = selectedMimeType
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, many)
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, OPEN_ATTACHMENT)
        } catch (_: RuntimeException) {
            pending = null
            result.error("attachment", "Could not open the document picker", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == SAVE_ATTACHMENT && pending != null) {
            onSaveResult(data?.data?.takeIf { resultCode == Activity.RESULT_OK })
            return
        }
        if (requestCode != OPEN_ATTACHMENT || pending == null) return
        val uris = if (resultCode != Activity.RESULT_OK) emptyList() else {
            val clip = data?.clipData
            if (clip == null) listOfNotNull(data?.data) else (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        }
        if (uris.isEmpty()) {
            finish { it.success(null) }
            return
        }
        reader.execute {
            try {
                val file: Any = when {
                    several -> copyAll(uris)
                    copying -> copy(uris.first())
                    else -> read(uris.first())
                }
                activity.runOnUiThread { finish { it.success(file) } }
            } catch (_: AttachmentSizeException) {
                activity.runOnUiThread { finish { it.error("attachmentSize", "File size is outside the supported range", null) } }
            } catch (_: Exception) {
                activity.runOnUiThread { finish { it.error("attachment", "Could not read the selected document", null) } }
            }
        }
    }

    private fun read(uri: Uri): Map<String, Any> {
        require(uri.scheme == "content")
        val resolver = activity.contentResolver
        val metadata = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
        val name = metadata?.use {
            if (!it.moveToFirst()) return@use null
            val sizeColumn = it.getColumnIndex(OpenableColumns.SIZE)
            if (sizeColumn >= 0 && !it.isNull(sizeColumn) && it.getLong(sizeColumn) > MAX_BYTES) {
                throw AttachmentSizeException()
            }
            val nameColumn = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (nameColumn >= 0) it.getString(nameColumn) else null
        } ?: "attachment"
        val buffer = ByteArray(MAX_BYTES + 1)
        try {
            val stream = resolver.openInputStream(uri) ?: throw IOException("Document unavailable")
            var length = 0
            stream.use {
                while (length < buffer.size) {
                    val received = it.read(buffer, length, minOf(32 * 1024, buffer.size - length))
                    if (received < 0) break
                    if (received == 0) throw IOException("Document stream stopped making progress")
                    length += received
                }
            }
            if (length !in 1..MAX_BYTES) throw AttachmentSizeException()
            return mapOf("name" to name, "bytes" to buffer.copyOf(length))
        } finally {
            buffer.fill(0)
        }
    }

    private fun displayName(uri: Uri): String {
        val cursor = activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        return cursor?.use {
            val column = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (it.moveToFirst() && column >= 0) it.getString(column) else null
        } ?: "attachment"
    }

    private fun copyAll(uris: List<Uri>): List<Map<String, Any>> {
        val copies = mutableListOf<Map<String, Any>>()
        try {
            uris.take(MAX_FILES).forEach { copies += copy(it) }
        } catch (error: Exception) {
            copies.forEach { File(it["path"] as String).delete() }
            throw error
        }
        return copies
    }

    /** Copies the document to the private cache; Dart removes the copy. */
    private fun copy(uri: Uri): Map<String, Any> {
        require(uri.scheme == "content")
        val directory = File(activity.cacheDir, "outgoing").apply { mkdirs() }
        val target = File(directory, UUID.randomUUID().toString())
        try {
            val stream = activity.contentResolver.openInputStream(uri) ?: throw IOException("Document unavailable")
            var length = 0L
            stream.use { input ->
                target.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val received = input.read(buffer)
                        if (received < 0) break
                        length += received
                        if (length > maxFile) throw AttachmentSizeException()
                        output.write(buffer, 0, received)
                    }
                    buffer.fill(0)
                }
            }
            if (length == 0L) throw AttachmentSizeException()
            return mapOf("name" to displayName(uri), "path" to target.absolutePath)
        } catch (error: Exception) {
            target.delete()
            throw error
        }
    }

    private fun save(path: String, name: String, result: MethodChannel.Result) {
        val source = File(path)
        // Only a file this app exported to its own cache.
        val inCache = source.canonicalPath.startsWith(activity.cacheDir.canonicalPath + File.separator)
        if (pending != null || !inCache || !source.isFile) {
            result.error("attachment", "Could not save the file", null)
            return
        }
        pending = result
        saving = source
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, name)
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, SAVE_ATTACHMENT)
        } catch (_: RuntimeException) {
            pending = null
            saving = null
            result.error("attachment", "Could not open the document picker", null)
        }
    }

    private fun onSaveResult(uri: Uri?) {
        val source = saving
        saving = null
        if (uri == null || source == null) {
            finish { it.success(false) }
            return
        }
        reader.execute {
            try {
                val output = activity.contentResolver.openOutputStream(uri, "wt") ?: throw IOException("Document unavailable")
                output.use { sink -> source.inputStream().use { it.copyTo(sink, 64 * 1024) } }
                activity.runOnUiThread { finish { it.success(true) } }
            } catch (_: Exception) {
                activity.runOnUiThread { finish { it.error("attachment", "Could not save the file", null) } }
            }
        }
    }

    private fun finish(deliver: (MethodChannel.Result) -> Unit) {
        val result = pending ?: return
        pending = null
        deliver(result)
    }

    override fun close() {
        channel.setMethodCallHandler(null)
        pending = null
        reader.shutdownNow()
    }

    private class AttachmentSizeException : IOException()

    private companion object {
        const val OPEN_ATTACHMENT = 10422
        const val SAVE_ATTACHMENT = 10424
        const val MAX_FILES = 30
        const val MAX_FILE = 100L * 1024 * 1024
        const val MAX_BYTES = 8 * 1024 * 1024
    }
}
