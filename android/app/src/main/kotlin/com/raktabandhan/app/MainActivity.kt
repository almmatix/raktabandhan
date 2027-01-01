package com.raktabandhan.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.ActivityManager
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Vibrator
import android.provider.MediaStore
import android.telecom.Connection
import android.view.WindowManager
import com.hiennv.flutter_callkit_incoming.CallkitConnection
import com.hiennv.flutter_callkit_incoming.CallkitConstants
import com.hiennv.flutter_callkit_incoming.FlutterCallkitIncomingPlugin
import com.hiennv.flutter_callkit_incoming.getDataActiveCalls
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var calls: MethodChannel? = null
    private var callLive = false
    private var callOnScreen = false
    private var tone: ToneGenerator? = null
    private var toneName: String? = null
    private var earLock: PowerManager.WakeLock? = null
    private val main = Handler(Looper.getMainLooper())
    private var normalCallSeen = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Android closed the app to save memory and restores it with the intent
        // that first opened it: a call answered hours ago must not open again.
        if (savedInstanceState != null) intent = Intent(this, javaClass)
        // Answered on a locked phone: the call must be visible before Flutter draws.
        if (answeredCall(intent) != null) showOverLock(true)
        super.onCreate(savedInstanceState)
        createNotificationChannels()
        closeOtherCopies()
    }

    /**
     * After a restart or an update of the phone, Answer opens the app beside
     * its old entry in "recent apps". That entry would start a second copy.
     */
    private fun closeOtherCopies() = getSystemService(ActivityManager::class.java).appTasks.forEach { task ->
        try {
            val info = task.taskInfo
            @Suppress("DEPRECATION") // Its replacement needs Android 10.
            if (info.baseIntent.component == componentName && info.id != taskId) task.finishAndRemoveTask()
        } catch (_: IllegalArgumentException) {
            // It closed in this moment.
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        calls = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rakta_bandhan/calls").apply {
            setMethodCallHandler(::onCallMethod)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val answered = answeredCall(intent) ?: return
        showOverLock(true)
        calls?.invokeMethod("answered", answered)
    }

    override fun onDestroy() {
        // The call's sound lives in this screen: swiping the app away hangs up,
        // so its "ongoing call" notification must not stay behind.
        if (callLive) FlutterCallkitIncomingPlugin.getInstance()?.endAllCalls()
        setTone(null)
        setNear(false)
        setVibrating(false)
        main.removeCallbacks(holdWatch)
        super.onDestroy()
    }

    /** lib/services/native_call.dart is the other end of this channel. */
    private fun onCallMethod(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // Once only: a restored screen must not answer again.
            "takeAnswered" -> {
                result.success(answeredCall(intent))
                intent = Intent(this, javaClass)
            }
            "state" -> {
                callLive = call.argument<Boolean>("live") == true
                val onScreen = call.argument<Boolean>("onScreen") == true
                if (onScreen != callOnScreen) {
                    showOverLock(onScreen)
                    // The rest of the app stays behind the lock.
                    if (!onScreen && keyguard.isKeyguardLocked) moveTaskToBack(true)
                }
                setNear(call.argument<Boolean>("near") == true)
                setTone(call.argument<String>("tone"))
                letTelecomResume()
                result.success(null)
            }
            "vibrate" -> {
                setVibrating(call.arguments == true)
                result.success(null)
            }
            "unlock" -> unlock(result)
            // As the push plugin decides it: otherwise a push rings the phone's
            // own page, and both would ring and stop the same call.
            "inFront" -> result.success(!keyguard.isKeyguardLocked && ActivityManager.RunningAppProcessInfo()
                .also(ActivityManager::getMyMemoryState).importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND)
            // False once Telecom ended the call itself: hung up from a headset
            // or car, or replaced by a normal phone call.
            "alive" -> result.success(CallkitConnection.find(call.arguments as String) != null)
            // "Resume" on the call page: Android puts the other call on hold.
            "resume" -> {
                CallkitConnection.find(call.arguments as String)?.takeIf { it.state == Connection.STATE_HOLDING }?.onUnhold()
                result.success(null)
            }
            "hasCamera" -> result.success(Intent(MediaStore.ACTION_IMAGE_CAPTURE).resolveActivity(packageManager) != null)
            "health" -> result.success(
                mapOf(
                    "mic" to (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED),
                    "restricted" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                        getSystemService(ActivityManager::class.java).isBackgroundRestricted),
                    "maker" to Build.MANUFACTURER.lowercase(),
                )
            )
            else -> result.notImplemented()
        }
    }

    private val keyguard: KeyguardManager get() = getSystemService(KeyguardManager::class.java)

    /** The call whose Answer button sent [intent] (the call plugin's ringing page). */
    private fun answeredCall(intent: Intent?): Map<String, String?>? {
        if (intent?.action != CallkitConstants.ACTION_CALL_ACCEPT) return null
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        val data = intent.getBundleExtra(FlutterCallkitIncomingPlugin.EXTRA_CALLKIT_CALL_DATA) ?: return null
        return mapOf(
            "id" to data.getString(CallkitConstants.EXTRA_CALLKIT_ID),
            "name" to data.getString(CallkitConstants.EXTRA_CALLKIT_NAME_CALLER),
        )
    }

    private fun showOverLock(on: Boolean) {
        callOnScreen = on
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
            return
        }
        @Suppress("DEPRECATION")
        val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
        if (on) window.addFlags(flags) else window.clearFlags(flags)
    }

    private fun unlock(result: MethodChannel.Result) {
        if (!keyguard.isKeyguardLocked) return result.success(true)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return result.success(false)
        keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() = result.success(true)
            override fun onDismissCancelled() = result.success(false)
            override fun onDismissError() = result.success(false)
        })
    }

    /**
     * When a normal phone call ends, Telecom takes ours off hold, but if the
     * other person hung up only when ours can't be held by hand: so it says
     * that for as long as it is on hold.
     */
    private fun letTelecomResume() {
        ourCalls().forEach {
            val byHand = Connection.CAPABILITY_SUPPORT_HOLD
            it.connectionCapabilities = it.connectionCapabilities.run { if (it.state == Connection.STATE_HOLDING) and(byHand.inv()) else or(byHand) }
        }
        main.removeCallbacks(holdWatch)
        holdWatch.run()
    }

    private fun ourCalls() = getDataActiveCalls(this).mapNotNull { CallkitConnection.find(it.id) }

    /**
     * From Android 15 Telecom leaves ours on hold when this person hung up the
     * normal call: then it comes back once the phone's "in a normal call" sound
     * mode, seen before, is gone. The call plugin (3.1.6) does that too, but
     * also when Android never set that mode: two seconds after the person
     * answered, it put their normal call on hold. So its own watch is stopped;
     * without the mode there is the Resume button.
     */
    private val holdWatch = object : Runnable {
        override fun run() {
            val held = ourCalls().filter { it.state == Connection.STATE_HOLDING }
            if (held.isEmpty()) {
                normalCallSeen = false
                return
            }
            held.forEach {
                runCatching { CallkitConnection::class.java.getDeclaredMethod("stopResumeWatcher").apply { isAccessible = true }.invoke(it) }
            }
            when (getSystemService(AudioManager::class.java).mode) {
                AudioManager.MODE_IN_CALL -> normalCallSeen = true
                AudioManager.MODE_RINGTONE -> Unit // the next one rings
                else -> if (normalCallSeen) held.forEach { it.onUnhold() }
            }
            main.postDelayed(this, 500)
        }
    }

    /** Screen off while the phone is at the ear, as in a normal call. */
    @SuppressLint("WakelockTimeout") // Held for as long as the call lasts.
    private fun setNear(on: Boolean) {
        val power = getSystemService(PowerManager::class.java)
        if (on && earLock == null && power.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) {
            earLock = power.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "RaktaBandhan:call").also { it.acquire() }
        } else if (!on) {
            earLock?.release()
            earLock = null
        }
    }

    /** As any ringing phone: Android itself leaves it out in silent mode. */
    private fun setVibrating(on: Boolean) {
        val vibrator = getSystemService(Vibrator::class.java)
        if (!on) return vibrator.cancel()
        val asRingtone = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build()
        @Suppress("DEPRECATION") // Its replacement needs Android 8.
        vibrator.vibrate(longArrayOf(0, 1000, 1000), 0, asRingtone)
    }

    /** What the caller hears while waiting: "ringback" or "busy", in the call's own volume and headset. */
    private fun setTone(name: String?) {
        if (name == toneName) return
        toneName = name
        tone?.release()
        tone = null
        if (name == null) return
        try {
            tone = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 70).also {
                it.startTone(if (name == "busy") ToneGenerator.TONE_SUP_BUSY else ToneGenerator.TONE_SUP_RINGTONE)
            }
        } catch (_: RuntimeException) {
            // No free audio track: the call goes on without the tone.
        }
    }

    /**
     * The channels the Cloud Functions push to (functions/src/index.ts,
     * `Channel`). Created on every launch — a no-op once they exist, and
     * users can tune each one separately in system settings. Incoming calls
     * use flutter_callkit_incoming's own channel.
     */
    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return

        // res/raw/urgent_alert.wav is two ring cycles (~6 s) of
        // assets/sounds/urgent_alert.wav: a channel sound plays once per alert.
        val urgentSound = Uri.parse(
            "${ContentResolver.SCHEME_ANDROID_RESOURCE}://$packageName/${R.raw.urgent_alert}"
        )
        val alarmAudio = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()

        manager.createNotificationChannels(
            listOf(
                NotificationChannel("messages", "Messages", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Chat messages and missed calls from the person you're matched with"
                    // Locked phone: "New message", not the text.
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                },
                NotificationChannel("requests", "Blood requests", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Nearby requests you can help with, and updates on your own requests"
                },
                // Normal (non-urgent) requests raised between 10 pm and 7 am IST
                // arrive here, silently; urgent and critical ones still ring.
                NotificationChannel("requests_quiet", "Blood requests at night", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Non-urgent nearby requests raised between 10 pm and 7 am, delivered without sound"
                },
                NotificationChannel("urgent_alerts", "Urgent alerts", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Loud alert for urgent, compatible requests near you (only if you turned urgent alerts on)"
                    setSound(urgentSound, alarmAudio)
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 400, 200, 400, 200, 400)
                },
                NotificationChannel("general", "Announcements", NotificationManager.IMPORTANCE_DEFAULT).apply {
                    description = "Occasional announcements from the Rakta Bandhan team"
                },
            )
        )
    }
}
