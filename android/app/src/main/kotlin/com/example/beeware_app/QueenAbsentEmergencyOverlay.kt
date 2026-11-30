package com.example.beeware_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.display.DisplayManager
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.util.Log
import android.util.TypedValue
import android.view.ContextThemeWrapper
import android.view.Display
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Native Android Queen Absent Alert pop-up strictly for Queen Absent alerts.
 *
 * Displays directly on top of the Home screen, other apps, or lock screen WITHOUT
 * launching or opening MainActivity (the BeeWare app). Loops `res/raw/queen_absent_alert.mp3`
 * on the Android ALARM audio stream and vibrates continuously until dismissed.
 */
object QueenAbsentEmergencyOverlay {
    private const val TAG = "BeeWareEmergency"
    private const val EMERGENCY_CHANNEL_ID = "beeware_queen_absent_alert_v2"
    private const val SILENT_COMPANION_CHANNEL_ID = "beeware_queen_absent_active_status_v1"
    const val EMERGENCY_NOTIF_ID = 911001
    private const val DEDUP_WINDOW_MS = 20_000L

    private val mainHandler = Handler(Looper.getMainLooper())
    private val vibrationPattern = longArrayOf(0, 1000, 300, 500, 300, 500, 500)

    @Volatile
    private var overlayView: View? = null

    @Volatile
    private var overlayWindowManager: WindowManager? = null

    @Volatile
    private var mediaPlayer: MediaPlayer? = null

    @Volatile
    private var vibrator: Vibrator? = null

    @Volatile
    private var lastTriggeredAtMs: Long = 0L

    @Volatile
    private var isShowing: Boolean = false

    fun canDrawOverlays(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(context)
        } else {
            true
        }
    }

    fun show(context: Context, title: String, body: String, bypassDedup: Boolean = false) {
        val appContext = context.applicationContext
        val now = System.currentTimeMillis()
        if (!bypassDedup && (isShowing || (now - lastTriggeredAtMs) < DEDUP_WINDOW_MS)) {
            Log.d(TAG, "Suppressed duplicate Queen Absent emergency overlay within dedup window.")
            return
        }
        lastTriggeredAtMs = now

        mainHandler.post {
            wakeScreenBriefly(appContext)
            val overlayGranted = canDrawOverlays(appContext)
            var shownOnScreen = false

            if (overlayGranted) {
                shownOnScreen = showSystemOverlay(appContext, title, body)
                // If WindowManager overlay couldn't attach (some OEM ROMs restrict background overlays),
                // directly launch the translucent EmergencyAlertActivity (permitted by SYSTEM_ALERT_WINDOW)
                // which shows ONLY the floating card—never MainActivity.
                if (!shownOnScreen) {
                    shownOnScreen = launchTranslucentAlertActivity(appContext, title, body)
                }
            }

            // Use SystemUI's privileged alarm notification with FLAG_INSISTENT so
            // queen_absent_alert.mp3 loops continuously at full alarm volume and is NEVER
            // muted by Android 15–17 background AudioHardening. Tapping OK on the
            // overlay cancels this exact notification ID and silences the siren instantly.
            postLoopingAlarmNotification(
                context = appContext,
                title = title,
                body = body,
                includeFullScreenIntent = !shownOnScreen
            )
        }
    }

    fun dismiss(context: Context) {
        val appContext = context.applicationContext
        mainHandler.post {
            isShowing = false
            stopLoopingAlarmSound()
            stopLoopingVibration()
            removeOverlayView(appContext)
            cancelEmergencyNotifications(appContext)
            EmergencyAlertActivity.finishIfRunning()
            Log.d(TAG, "Queen Absent emergency alert dismissed and silenced.")
        }
    }

    private fun wakeScreenBriefly(context: Context) {
        try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            @Suppress("DEPRECATION")
            val wakeLock = pm.newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                "BeeWare:QueenAbsentEmergencyWake"
            )
            wakeLock.acquire(5_000L)
        } catch (e: Exception) {
            Log.w(TAG, "Unable to acquire wake lock: ${e.message}")
        }
    }

    private fun showSystemOverlay(context: Context, title: String, body: String): Boolean {
        removeOverlayView(context)
        return try {
            // Android 11+ requires a visual WindowContext bound to the default display
            // for TYPE_APPLICATION_OVERLAY (especially strictly enforced on MIUI/HyperOS/OneUI).
            val overlayContext: Context = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val dm = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
                val defaultDisplay = dm.getDisplay(Display.DEFAULT_DISPLAY)
                if (defaultDisplay != null) {
                    context.createDisplayContext(defaultDisplay)
                        .createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null)
                } else {
                    context
                }
            } else {
                context
            }

            val themedContext = ContextThemeWrapper(overlayContext, android.R.style.Theme_DeviceDefault_Light)
            val wm = overlayContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val cardContainer = buildEmergencyPopupView(themedContext, title, body) {
                dismiss(context)
            }

            val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_PHONE
            }

            val flags = (WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                    or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    or WindowManager.LayoutParams.FLAG_DIM_BEHIND)

            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
                windowType,
                flags,
                PixelFormat.TRANSLUCENT
            ).apply {
                gravity = Gravity.CENTER
                dimAmount = 0.68f
            }

            wm.addView(cardContainer, params)
            overlayView = cardContainer
            overlayWindowManager = wm
            isShowing = true
            Log.i(TAG, "Displayed native Queen Absent Alert overlay directly on screen without opening app.")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to attach system overlay: ${e.message}")
            false
        }
    }

    private fun launchTranslucentAlertActivity(context: Context, title: String, body: String): Boolean {
        return try {
            val intent = Intent(context, EmergencyAlertActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_NO_ANIMATION
                putExtra(EmergencyAlertActivity.EXTRA_TITLE, title)
                putExtra(EmergencyAlertActivity.EXTRA_BODY, body)
            }
            context.startActivity(intent)
            isShowing = true
            Log.i(TAG, "Launched translucent EmergencyAlertActivity directly over current screen.")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Unable to launch translucent EmergencyAlertActivity from background: ${e.message}")
            false
        }
    }

    private fun removeOverlayView(context: Context) {
        val view = overlayView ?: return
        try {
            val wm = overlayWindowManager ?: (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
            wm.removeViewImmediate(view)
        } catch (e: Exception) {
            Log.w(TAG, "Overlay removeView warning: ${e.message}")
        } finally {
            overlayView = null
            overlayWindowManager = null
        }
    }

    fun startLoopingAlarmSound(context: Context) {
        stopLoopingAlarmSound()
        try {
            val soundUri = Uri.parse("android.resource://${context.packageName}/${R.raw.queen_absent_alert}")
            val player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                setDataSource(context, soundUri)
                isLooping = true
                prepare()
                start()
            }
            mediaPlayer = player
            Log.i(TAG, "Started looping queen_absent_alert.mp3 on USAGE_ALARM.")
        } catch (e: Exception) {
            Log.e(TAG, "Error playing queen_absent_alert.mp3: ${e.message}")
        }
    }

    fun stopLoopingAlarmSound() {
        try {
            mediaPlayer?.let {
                if (it.isPlaying) {
                    it.stop()
                }
                it.release()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping MediaPlayer: ${e.message}")
        } finally {
            mediaPlayer = null
        }
    }

    fun startLoopingVibration(context: Context) {
        stopLoopingVibration()
        try {
            val vib = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            vibrator = vib
            if (vib != null && vib.hasVibrator()) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    val effect = VibrationEffect.createWaveform(vibrationPattern, 0)
                    val attrs = VibrationAttributes.Builder()
                        .setUsage(VibrationAttributes.USAGE_ALARM)
                        .build()
                    vib.vibrate(effect, attrs)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val effect = VibrationEffect.createWaveform(vibrationPattern, 0)
                    @Suppress("DEPRECATION")
                    vib.vibrate(effect)
                } else {
                    @Suppress("DEPRECATION")
                    vib.vibrate(vibrationPattern, 0)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error starting vibration: ${e.message}")
        }
    }

    fun stopLoopingVibration() {
        try {
            vibrator?.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping vibration: ${e.message}")
        } finally {
            vibrator = null
        }
    }

    private fun postSilentCompanionNotification(context: Context, title: String, body: String) {
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    SILENT_COMPANION_CHANNEL_ID,
                    "Queen Absent Active Alarm",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Companion status notification while Queen Absent Alert alarm is active"
                    setSound(null, null)
                    enableVibration(false)
                    enableLights(true)
                    lightColor = Color.parseColor("#D32F2F")
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                nm.createNotificationChannel(channel)
            }

            val silenceIntent = Intent(context, QueenAbsentSilenceReceiver::class.java).apply {
                action = QueenAbsentSilenceReceiver.ACTION_SILENCE
            }
            val silencePendingIntent = PendingIntent.getBroadcast(
                context,
                EMERGENCY_NOTIF_ID,
                silenceIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, SILENT_COMPANION_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            val notification = builder
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(body)
                .setSubText("Queen Absent Alert")
                .setColor(Color.parseColor("#D32F2F"))
                .setCategory(Notification.CATEGORY_ALARM)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setAutoCancel(true)
                .setDeleteIntent(silencePendingIntent)
                .setContentIntent(silencePendingIntent)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .addAction(
                    Notification.Action.Builder(
                        null,
                        "Dismiss / Silence Alarm",
                        silencePendingIntent
                    ).build()
                )
                .build()

            nm.notify(EMERGENCY_NOTIF_ID, notification)
        } catch (e: Exception) {
            Log.w(TAG, "Companion notification error: ${e.message}")
        }
    }

    private fun postLoopingAlarmNotification(
        context: Context,
        title: String,
        body: String,
        includeFullScreenIntent: Boolean
    ) {
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val soundUri = Uri.parse("android.resource://${context.packageName}/${R.raw.queen_absent_alert}")

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val audioAttrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                val channel = NotificationChannel(
                    EMERGENCY_CHANNEL_ID,
                    "Queen Absent Alert",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Continuous alarm siren when a queen bee is absent"
                    setSound(soundUri, audioAttrs)
                    enableVibration(true)
                    vibrationPattern = this@QueenAbsentEmergencyOverlay.vibrationPattern
                    enableLights(true)
                    lightColor = Color.parseColor("#D32F2F")
                    setBypassDnd(true)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                nm.createNotificationChannel(channel)
            }

            val silenceIntent = Intent(context, QueenAbsentSilenceReceiver::class.java).apply {
                action = QueenAbsentSilenceReceiver.ACTION_SILENCE
            }
            val silencePendingIntent = PendingIntent.getBroadcast(
                context,
                EMERGENCY_NOTIF_ID,
                silenceIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, EMERGENCY_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            builder
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(body)
                .setSubText("Queen Absent Alert")
                .setColor(Color.parseColor("#D32F2F"))
                .setCategory(Notification.CATEGORY_ALARM)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setDeleteIntent(silencePendingIntent)
                .setAutoCancel(true)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .addAction(
                    Notification.Action.Builder(
                        null,
                        "Dismiss / Silence Alarm",
                        silencePendingIntent
                    ).build()
                )

            if (includeFullScreenIntent) {
                val fullScreenIntent = Intent(context, EmergencyAlertActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    putExtra(EmergencyAlertActivity.EXTRA_TITLE, title)
                    putExtra(EmergencyAlertActivity.EXTRA_BODY, body)
                }
                val fullScreenPendingIntent = PendingIntent.getActivity(
                    context,
                    EMERGENCY_NOTIF_ID + 1,
                    fullScreenIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                builder
                    .setFullScreenIntent(fullScreenPendingIntent, true)
                    .setContentIntent(fullScreenPendingIntent)
            } else {
                builder.setContentIntent(silencePendingIntent)
            }

            val notification = builder.build()
            notification.flags = notification.flags or Notification.FLAG_INSISTENT
            nm.notify(EMERGENCY_NOTIF_ID, notification)
            Log.i(TAG, "Posted looping SystemUI Queen Absent Alert notification (queen_absent_alert.mp3, fullScreenIntent=$includeFullScreenIntent).")
        } catch (e: Exception) {
            Log.e(TAG, "Queen Absent Alert notification error: ${e.message}")
        }
    }

    private fun cancelEmergencyNotifications(context: Context) {
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(EMERGENCY_NOTIF_ID)
        } catch (e: Exception) {
            Log.w(TAG, "Cancel notification error: ${e.message}")
        }
    }

    /**
     * Builds the native Queen Absent Alert pop-up card shared by both the
     * system overlay (`TYPE_APPLICATION_OVERLAY`) and the lock-screen fallback Activity.
     */
    fun buildEmergencyPopupView(
        context: Context,
        title: String,
        body: String,
        onDismiss: () -> Unit
    ): View {
        fun dp(value: Int): Int = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            context.resources.displayMetrics
        ).toInt()

        val timeText = SimpleDateFormat("hh:mm a", Locale.US).format(Date())

        // Dimmed backdrop covering screen while keeping Home screen / current app visible behind
        val rootScrim = FrameLayout(context).apply {
            setBackgroundColor(Color.parseColor("#B8000000"))
            setPadding(dp(20), dp(32), dp(20), dp(32))
            isClickable = true
            isFocusable = true
        }

        // Bold red-bordered rounded white emergency alert card
        val cardBg = GradientDrawable().apply {
            setColor(Color.WHITE)
            cornerRadius = dp(18).toFloat()
            setStroke(dp(3), Color.parseColor("#D32F2F"))
        }

        val card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            elevation = dp(12).toFloat()
            clipToOutline = true
        }

        // Red Queen Absent Alert header banner
        val headerBg = GradientDrawable().apply {
            setColor(Color.parseColor("#D32F2F"))
            cornerRadii = floatArrayOf(
                dp(15).toFloat(), dp(15).toFloat(),
                dp(15).toFloat(), dp(15).toFloat(),
                0f, 0f, 0f, 0f
            )
        }

        val headerRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = headerBg
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }

        val iconCircleBg = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.parseColor("#38FFFFFF"))
        }
        val iconBadge = TextView(context).apply {
            text = "⚠"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            gravity = Gravity.CENTER
            background = iconCircleBg
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44)).apply {
                marginEnd = dp(12)
            }
        }

        val headerTextCol = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val headerTitle = TextView(context).apply {
            text = "QUEEN ABSENT ALERT"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
            typeface = Typeface.DEFAULT_BOLD
            letterSpacing = 0.08f
        }

        val headerSubtitle = TextView(context).apply {
            text = "BEEWARE CRITICAL  •  $timeText"
            setTextColor(Color.parseColor("#FDECEC"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(2), 0, 0)
        }

        headerTextCol.addView(headerTitle)
        headerTextCol.addView(headerSubtitle)
        headerRow.addView(iconBadge)
        headerRow.addView(headerTextCol)
        card.addView(headerRow)

        // Body content container
        val contentCol = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(18), dp(20), dp(20))
        }

        val alertTitleView = TextView(context).apply {
            text = title.uppercase(Locale.US)
            setTextColor(Color.parseColor("#B71C1C"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.DEFAULT_BOLD
        }

        val alertBodyView = TextView(context).apply {
            text = body
            setTextColor(Color.parseColor("#1F2937"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
            setLineSpacing(dp(4).toFloat(), 1.0f)
            setPadding(0, dp(10), 0, dp(14))
        }

        // Action tip box
        val tipBg = GradientDrawable().apply {
            setColor(Color.parseColor("#FFF3F3"))
            cornerRadius = dp(10).toFloat()
            setStroke(dp(1), Color.parseColor("#FFCDD2"))
        }
        val tipView = TextView(context).apply {
            text = "Inspect brood frames promptly for queen presence or emergency queen cells."
            setTextColor(Color.parseColor("#7F1D1D"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            background = tipBg
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }

        // Primary OK • SILENCE ALARM button
        val btnBg = GradientDrawable().apply {
            setColor(Color.parseColor("#D32F2F"))
            cornerRadius = dp(12).toFloat()
        }
        val dismissBtn = Button(context).apply {
            text = "OK  •  SILENCE ALARM"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
            typeface = Typeface.DEFAULT_BOLD
            isAllCaps = true
            background = btnBg
            setPadding(dp(16), dp(14), dp(16), dp(14))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(18)
            }
            setOnClickListener { onDismiss() }
        }

        contentCol.addView(alertTitleView)
        contentCol.addView(alertBodyView)
        contentCol.addView(tipView)
        contentCol.addView(dismissBtn)
        card.addView(contentCol)

        val cardParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER
        )
        rootScrim.addView(card, cardParams)
        return rootScrim
    }
}
