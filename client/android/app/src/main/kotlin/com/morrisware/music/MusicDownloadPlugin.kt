package com.morrisware.music

import android.content.ContentUris
import android.content.ContentValues
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

class MusicDownloadPlugin(private val activity: MainActivity) :
    MethodChannel.MethodCallHandler {

    private val resolver get() = activity.contentResolver

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "scan" -> result.success(scanDownloads())
                "publish" -> {
                    val relativePath = call.argument<String>("relativePath")
                    val tempPath = call.argument<String>("tempPath")
                    if (relativePath.isNullOrEmpty() || tempPath.isNullOrEmpty()) {
                        result.error("invalid_args", "relativePath and tempPath required", null)
                        return
                    }
                    result.success(publishDownload(relativePath, tempPath))
                }
                "delete" -> {
                    val relativePath = call.argument<String>("relativePath")
                    if (relativePath.isNullOrEmpty()) {
                        result.error("invalid_args", "relativePath required", null)
                        return
                    }
                    result.success(deleteDownload(relativePath))
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("music_download", e.message, null)
        }
    }

  private fun collectionRoot(): String =
      "${Environment.DIRECTORY_MUSIC}/$LIBRARY_FOLDER"

    private fun parseKey(relativePath: String): Pair<String, String>? {
        val segments = relativePath.split('/').filter { it.isNotEmpty() }
        if (segments.isEmpty()) {
            return null
        }
        for (segment in segments) {
            if (segment == "." || segment == "..") {
                return null
            }
        }
        val fileName = segments.last()
        val parent = segments.dropLast(1).joinToString("/")
        val storeRelative =
            if (parent.isEmpty()) {
                "${collectionRoot()}/"
            } else {
                "${collectionRoot()}/$parent/"
            }
        return storeRelative to fileName
    }

    private fun keyFromStore(relativePath: String?, displayName: String?): String? {
        if (relativePath == null || displayName == null) {
            return null
        }
        val root = "${collectionRoot()}/"
        if (!relativePath.startsWith(root)) {
            return null
        }
        val tail = relativePath.removePrefix(root).trimEnd('/')
        return if (tail.isEmpty()) {
            displayName
        } else {
            "$tail/$displayName"
        }
    }

    private fun scanDownloads(): List<Map<String, String>> {
        val projection =
            arrayOf(
                MediaStore.Audio.Media._ID,
                MediaStore.Audio.Media.DISPLAY_NAME,
                MediaStore.Audio.Media.RELATIVE_PATH,
            )
        val selection = "${MediaStore.Audio.Media.RELATIVE_PATH} LIKE ?"
        val args = arrayOf("${collectionRoot()}/%")
        val out = mutableListOf<Map<String, String>>()
        resolver
            .query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                projection,
                selection,
                args,
                null,
            )
            ?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
                val pathCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.RELATIVE_PATH)
                while (cursor.moveToNext()) {
                    val id = cursor.getLong(idCol)
                    val displayName = cursor.getString(nameCol)
                    val relativePath = cursor.getString(pathCol)
                    val key = keyFromStore(relativePath, displayName) ?: continue
                    val uri =
                        ContentUris.withAppendedId(
                            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                            id,
                        )
                    out.add(
                        mapOf(
                            "relativePath" to key,
                            "uri" to uri.toString(),
                        ),
                    )
                }
            }
        return out
    }

    private fun deleteByStorePath(storeRelative: String, displayName: String): Int {
        val selection =
            "${MediaStore.Audio.Media.RELATIVE_PATH} = ? AND " +
                "${MediaStore.Audio.Media.DISPLAY_NAME} = ?"
        val args = arrayOf(storeRelative, displayName)
        return resolver.delete(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, selection, args)
    }

    private fun publishDownload(relativePath: String, tempPath: String): String {
        val parsed = parseKey(relativePath) ?: throw IllegalArgumentException("unsafe path")
        val (storeRelative, displayName) = parsed
        val temp = File(tempPath)
        if (!temp.isFile) {
            throw IllegalArgumentException("temp file missing")
        }
        deleteByStorePath(storeRelative, displayName)

        val mimeType = guessMimeType(displayName)
        val values =
            ContentValues().apply {
                put(MediaStore.Audio.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.Audio.Media.RELATIVE_PATH, storeRelative)
                    put(MediaStore.Audio.Media.IS_PENDING, 1)
                }
            }
        val uri =
            resolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore insert failed")
        resolver.openOutputStream(uri)?.use { out ->
            FileInputStream(temp).use { input -> input.copyTo(out) }
        } ?: throw IllegalStateException("MediaStore openOutputStream failed")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val clearPending = ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) }
            resolver.update(uri, clearPending, null, null)
        }
        return uri.toString()
    }

    private fun deleteDownload(relativePath: String): Boolean {
        val parsed = parseKey(relativePath) ?: return false
        val (storeRelative, displayName) = parsed
        val deleted = deleteByStorePath(storeRelative, displayName)
        return deleted > 0
    }

    private fun guessMimeType(fileName: String): String {
        val lower = fileName.lowercase()
        return when {
            lower.endsWith(".flac") -> "audio/flac"
            lower.endsWith(".ogg") -> "audio/ogg"
            lower.endsWith(".wav") -> "audio/wav"
            lower.endsWith(".m4a") -> "audio/mp4"
            lower.endsWith(".aac") -> "audio/aac"
            else -> "audio/mpeg"
        }
    }

    companion object {
        private const val CHANNEL = "app.music/downloads"
        const val LIBRARY_FOLDER = "音乐库"

        fun register(engine: FlutterEngine, activity: MainActivity) {
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            channel.setMethodCallHandler(MusicDownloadPlugin(activity))
        }
    }
}