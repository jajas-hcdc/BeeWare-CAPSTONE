package com.example.beeware_app

import android.content.Context
import android.util.Log
import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService

/**
 * Custom FirebaseMessagingService that intercepts Queen Absent push alerts natively
 * so the Queen Absent Alert floating pop-up and looping siren trigger IMMEDIATELY
 * directly on the screen even when the BeeWare app is minimized or completely closed—
 * WITHOUT opening the BeeWare app.
 *
 * All other notifications (temperature, humidity, battery, sensor alerts) are forwarded
 * unchanged to FlutterFirebaseMessagingService.
 */
class BeeWareMessagingService : FlutterFirebaseMessagingService() {
    companion object {
        private const val TAG = "BeeWareMessagingService"
    }

    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        val data = remoteMessage.data
        val title = remoteMessage.notification?.title
            ?: data["title"]
            ?: ""
        val body = remoteMessage.notification?.body
            ?: data["message"]
            ?: data["body"]
            ?: ""
        val category = (data["category"] ?: "").lowercase()
        val titleAndBody = "$title $body".lowercase()

        // Never treat temperature, humidity, battery, or missing-sensor alerts as Queen Absent
        // even if a legacy payload includes queenStatus="Queen Absent" or similar.
        val isNonQueenAlert = listOf(
            "low temp",
            "high temp",
            "temperature",
            "high hum",
            "low hum",
            "humidity",
            "battery",
            "0 hz",
            "not detected",
            "no buzz",
            "sensor alert",
            "system verified"
        ).any { titleAndBody.contains(it) }

        val isQueenAbsent = !isNonQueenAlert && (
            category == "queen_absent" ||
                titleAndBody.contains("absent") ||
                titleAndBody.contains("queenless")
            )

        if (isQueenAbsent) {
            // Respect user's Push Notification preference from FlutterSharedPreferences
            val prefs = applicationContext.getSharedPreferences(
                "FlutterSharedPreferences",
                Context.MODE_PRIVATE
            )
            val pushEnabled = prefs.getBoolean("flutter.beeware_push_notifications_enabled", true)
            if (!pushEnabled) {
                Log.d(TAG, "Queen Absent push suppressed: user disabled push notifications.")
                return
            }

            // Respect < 500 Hz cricket/rain exclusion rule
            val freqFromData = data["frequency"]?.toIntOrNull()
            val freqFromText = Regex("(\\d+)\\s*hz", RegexOption.IGNORE_CASE)
                .find("$title $body")
                ?.groupValues?.getOrNull(1)
                ?.toIntOrNull()
            val parsedHz = freqFromData ?: freqFromText
            if (parsedHz != null && parsedHz >= 500) {
                Log.d(TAG, "Ignored >= 500 Hz Queen Absent push ($parsedHz Hz).")
                return
            }

            val displayTitle = if (title.isNotBlank()) title else "🚨 CRITICAL ALERT: Queen Bee Absent!"
            val displayBody = if (body.isNotBlank()) body else "Queen absence detected in hive telemetry. Inspect brood frames immediately."

            Log.i(TAG, "Intercepted Queen Absent FCM push -> triggering native Queen Absent Alert screen overlay without opening app.")
            QueenAbsentEmergencyOverlay.show(
                context = applicationContext,
                title = displayTitle,
                body = displayBody
            )
            return
        }

        // All non-Queen-Absent notifications keep exact normal Flutter/FCM behavior
        super.onMessageReceived(remoteMessage)
    }
}
