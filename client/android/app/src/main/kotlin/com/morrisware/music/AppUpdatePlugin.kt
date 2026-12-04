package com.morrisware.music

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Only exposes verified APKs in our private update cache to the installer. */
object AppUpdatePlugin {
    fun register(engine: FlutterEngine, activity: FlutterActivity) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "app.music/update")
            .setMethodCallHandler { call, result ->
                if (call.method != "install") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val path = call.argument<String>("path")
                        ?: throw IllegalArgumentException("缺少安装包路径")
                    val file = File(path).canonicalFile
                    val root = File(activity.cacheDir, "updates").canonicalFile
                    require(file.parentFile == root && file.isFile && file.extension == "apk") {
                        "无效的安装包路径"
                    }
                    @Suppress("DEPRECATION")
                    val info = activity.packageManager.getPackageArchiveInfo(file.path, 0)
                    require(info != null && info.packageName == activity.packageName) {
                        "安装包损坏或应用标识不匹配"
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !activity.packageManager.canRequestPackageInstalls()) {
                        activity.startActivity(Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:${activity.packageName}")
                        ))
                        result.success(false)
                    } else {
                        val uri = FileProvider.getUriForFile(
                            activity, "${activity.packageName}.updates", file
                        )
                        activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        })
                        result.success(true)
                    }
                } catch (error: Exception) {
                    result.error("INSTALL_FAILED", error.message ?: "无法启动安装程序", null)
                }
            }
    }
}
