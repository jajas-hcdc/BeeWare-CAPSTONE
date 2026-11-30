package com.example.beeware_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * BroadcastReceiver that silences the looping NDRRMC Queen Absent alarm and closes
 * the floating overlay when the user taps "Dismiss / Silence Alarm" or swipes
 * the companion notification in the Android notification shade.
 */
class QueenAbsentSilenceReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_SILENCE = "com.example.beeware_app.ACTION_SILENCE_QUEEN_ALARM"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == ACTION_SILENCE) {
            QueenAbsentEmergencyOverlay.dismiss(context)
        }
    }
}
