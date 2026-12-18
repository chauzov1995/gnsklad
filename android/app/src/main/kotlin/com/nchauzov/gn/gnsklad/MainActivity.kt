package com.nchauzov.gn.gnsklad

import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.PackageInfo
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
    private var installPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        registerSessionVault(this, messenger)
        registerCameraHandoff(applicationContext, messenger)
        MethodChannel(messenger, "gnsklad/device-journal").setMethodCallHandler { call, result ->
            if (call.method != "identity") {
                result.notImplemented()
            } else {
                try {
                    // Survives APK updates but is never cloned by Android Auto Backup.
                    val file = android.util.AtomicFile(java.io.File(noBackupFilesDir, "journal-installation"))
                    val id = try {
                        file.readFully().toString(Charsets.UTF_8)
                    } catch (_: java.io.FileNotFoundException) {
                        val generated = java.util.UUID.randomUUID().toString()
                        val stream = file.startWrite()
                        try {
                            stream.write(generated.toByteArray(Charsets.UTF_8))
                            file.finishWrite(stream)
                        } catch (e: Exception) {
                            file.failWrite(stream)
                            throw e
                        }
                        generated
                    }
                    require(java.util.UUID.fromString(id).toString() == id)
                    result.success(mapOf("installation" to id, "model" to Build.MODEL))
                } catch (_: Exception) {
                    result.error("journal_identity", "Не удалось прочитать ID установки", null)
                }
            }
        }
        MethodChannel(messenger, "gnsklad/supplier-pdf",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                if (call.method == "renderPage") {
                    try {
                        val path = requireNotNull(call.argument<String>("path"))
                        val index = requireNotNull(call.argument<Int>("page"))
                        result.success(renderSupplierPdfPage(filesDir, path, index))
                    } catch (e: Exception) {
                        result.error("pdf_read_error", "Не удалось прочитать страницу PDF", null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        // Reading a large archive and checking signatures must not stall the UI.
        MethodChannel(messenger, "gnsklad/apk", io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "validateApk" -> {
                            val path = call.argument<String>("path") ?: error("Не указан файл APK")
                            @Suppress("DEPRECATION")
                            val signatureFlags = PackageManager.GET_SIGNATURES
                            val apk = packageManager.getPackageArchiveInfo(path, signatureFlags)
                                ?: error("Сервер вернул повреждённый APK или другой файл")
                            val installed = packageManager.getPackageInfo(packageName, signatureFlags)
                            check(apk.packageName == packageName) { "APK предназначен для другого приложения" }
                            @Suppress("DEPRECATION")
                            val signedByApp = !installed.signatures.isNullOrEmpty() &&
                                apk.signatures?.toSet() == installed.signatures?.toSet()
                            check(signedByApp) { "Подпись APK отличается от установленного приложения" }
                            check(versionCode(apk) > versionCode(installed)) { "В скачанном APK нет более новой сборки" }
                            check(apk.versionName == call.argument<String>("version")) {
                                "Версия APK не совпадает с записью на сервере. Попробуйте позже."
                            }
                            val expected = call.argument<Number>("build")?.toLong()
                            check(expected == null || versionCode(apk) == expected) {
                                "Номер сборки APK не совпадает с записью на сервере. Попробуйте позже."
                            }
                            result.success(versionCode(apk))
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("invalid_apk", e.message, null)
                }
            }
        MethodChannel(messenger, "gnsklad/updates")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "requestInstallPermission" -> {
                            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()) {
                                result.success(true)
                            } else if (installPermissionResult != null) {
                                result.error("busy", "Запрос разрешения уже открыт", null)
                            } else {
                                installPermissionResult = result
                                try {
                                    startActivityForResult(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")), 7102)
                                } catch (e: Exception) {
                                    installPermissionResult = null
                                    throw e
                                }
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("update_error", e.message, null)
                }
            }
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 7102) {
            installPermissionResult?.success(Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                packageManager.canRequestPackageInstalls())
            installPermissionResult = null
        }
    }
}
