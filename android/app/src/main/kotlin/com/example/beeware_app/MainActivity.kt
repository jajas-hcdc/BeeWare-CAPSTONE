package com.example.beeware_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentValues
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val GALLERY_CHANNEL = "com.example.beeware_app/gallery"
    private val EMERGENCY_CHANNEL = "com.example.beeware_app/emergency_alert"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createNotificationChannel()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, GALLERY_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "saveImageToGallery") {
                    val bytes = call.argument<ByteArray>("bytes")
                    val fileName = call.argument<String>("fileName") ?: "BeeWare_QR.png"
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID_BYTES", "Image bytes are empty", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val savedUri = savePngToMediaStoreGallery(bytes, fileName)
                        result.success(savedUri)
                    } catch (e: Exception) {
                        result.error("SAVE_FAILED", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EMERGENCY_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "showQueenAbsentOverlay" -> {
                        val title = call.argument<String>("title")
                            ?: "CRITICAL ALERT: Queen Bee Absent!"
                        val body = call.argument<String>("body")
                            ?: "Queen absence detected in hive telemetry. Inspect brood frames immediately."
                        QueenAbsentEmergencyOverlay.show(
                            context = applicationContext,
                            title = title,
                            body = body
                        )
                        result.success(true)
                    }
                    "dismissQueenAbsentOverlay" -> {
                        QueenAbsentEmergencyOverlay.dismiss(applicationContext)
                        result.success(true)
                    }
                    "canDrawOverlays" -> {
                        result.success(QueenAbsentEmergencyOverlay.canDrawOverlays(applicationContext))
                    }
                    "getLastUpdateTime" -> {
                        try {
                            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                packageManager.getPackageInfo(
                                    packageName,
                                    android.content.pm.PackageManager.PackageInfoFlags.of(0)
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageInfo(packageName, 0)
                            }
                            result.success(pkgInfo.lastUpdateTime)
                        } catch (_: Exception) {
                            result.success(0L)
                        }
                    }
                    "requestOverlayPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                            !Settings.canDrawOverlays(applicationContext)
                        ) {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        }
                        result.success(true)
                    }
                    "openAppOtherPermissions" -> {
                        try {
                            // Xiaomi / Redmi / Poco (MIUI / HyperOS) direct "Other permissions" editor
                            val miuiIntent = Intent("miui.intent.action.APP_PERM_EDITOR").apply {
                                putExtra("extra_pkgname", packageName)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(miuiIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                val detailsIntent = Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(detailsIntent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("OPEN_SETTINGS_FAILED", e.message, null)
                            }
                        }
                    }
                    "openExternalUrl" -> {
                        val url = call.argument<String>("url")
                        if (!url.isNullOrBlank()) {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("OPEN_URL_FAILED", e.message, null)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun savePngToMediaStoreGallery(bytes: ByteArray, fileName: String): String {
        val resolver = applicationContext.contentResolver
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val contentValues = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                put(MediaStore.MediaColumns.MIME_TYPE, "image/png")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/BeeWare")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val imageUri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, contentValues)
                ?: throw Exception("Failed to create MediaStore entry")

            resolver.openOutputStream(imageUri)?.use { outputStream ->
                outputStream.write(bytes)
                outputStream.flush()
            } ?: throw Exception("Failed to open MediaStore output stream")

            contentValues.clear()
            contentValues.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(imageUri, contentValues, null, null)
            return imageUri.toString()
        } else {
            val picturesDir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                "BeeWare"
            )
            if (!picturesDir.exists()) {
                picturesDir.mkdirs()
            }
            val imageFile = File(picturesDir, fileName)
            FileOutputStream(imageFile).use { outputStream ->
                outputStream.write(bytes)
                outputStream.flush()
            }
            MediaScannerConnection.scanFile(
                applicationContext,
                arrayOf(imageFile.absolutePath),
                arrayOf("image/png"),
                null
            )
            return imageFile.absolutePath
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channelId = "beeware_urgent_alerts"
            val channelName = "BeeWare Urgent Alerts"
            val channelDescription = "Critical Queen and Hive Environmental Alerts"
            val importance = NotificationManager.IMPORTANCE_HIGH
            val channel = NotificationChannel(channelId, channelName, importance).apply {
                description = channelDescription
                enableVibration(true)
                enableLights(true)
            }
            val notificationManager = getSystemService(NotificationManager::class.java)
            notificationManager?.createNotificationChannel(channel)
        }
    }
}
