package com.example.beeware_app

import android.app.Activity
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import java.lang.ref.WeakReference

/**
 * Translucent, standalone emergency pop-up Activity used only as a lock-screen or
 * fallback pop-up for Queen Absent alerts when SYSTEM_ALERT_WINDOW is not yet granted.
 *
 * Uses `Theme.Translucent.NoTitleBar`, `taskAffinity=""`, and `excludeFromRecents="true"`
 * so ONLY the floating NDRRMC emergency card appears—never MainActivity / the BeeWare app.
 */
class EmergencyAlertActivity : Activity() {
    companion object {
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_BODY = "extra_body"
        private var activeRef: WeakReference<EmergencyAlertActivity>? = null

        fun finishIfRunning() {
            activeRef?.get()?.let { activity ->
                if (!activity.isFinishing) {
                    activity.finishAndRemoveTask()
                }
            }
            activeRef = null
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        activeRef = WeakReference(this)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        val title = intent?.getStringExtra(EXTRA_TITLE)
            ?: "CRITICAL ALERT: Queen Bee Absent!"
        val body = intent?.getStringExtra(EXTRA_BODY)
            ?: "Queen absence detected in hive telemetry. Inspect brood frames immediately."

        val popupView = QueenAbsentEmergencyOverlay.buildEmergencyPopupView(
            context = this,
            title = title,
            body = body
        ) {
            QueenAbsentEmergencyOverlay.dismiss(this)
            finishAndRemoveTask()
        }
        setContentView(popupView)
    }

    override fun onBackPressed() {
        // Require explicit acknowledgement via OK • SILENCE ALARM button (NDRRMC style)
    }

    override fun onDestroy() {
        if (activeRef?.get() == this) {
            activeRef = null
        }
        super.onDestroy()
    }
}
