package com.raktabandhan.app

import android.app.Application
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import com.hiennv.flutter_callkit_incoming.CallkitConnection
import com.hiennv.flutter_callkit_incoming.CallkitConstants
import com.hiennv.flutter_callkit_incoming.CallkitEventCallback
import com.hiennv.flutter_callkit_incoming.FlutterCallkitIncomingPlugin
import com.hiennv.flutter_callkit_incoming.getDataActiveCalls

/**
 * The call plugin (3.1.6) can't end a call that Android is still setting up.
 * Hung up within the first moments, it stayed in the phone's own list: the
 * phone remained in call mode, and the next call began with "Placing this
 * call will end your Rakta Bandhan call". So look again once it is set up.
 * Here, because an alert that rings starts the app without MainActivity.
 */
class App : Application(), CallkitEventCallback {
    override fun onCreate() {
        super.onCreate()
        FlutterCallkitIncomingPlugin.registerEventCallback(this)
    }

    /**
     * The plugin tells itself "ring", "connected" and "ended" by broadcast. Up
     * to Android 13 those wait behind every other app's, one by one: just after
     * a restart, or during a Play services update, a closed app didn't ring at
     * all. This puts them in the queue for what the person is waiting for.
     */
    override fun sendBroadcast(intent: Intent) {
        if (intent.`package` == packageName) intent.addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        super.sendBroadcast(intent)
    }

    override fun onCallEvent(event: CallkitEventCallback.CallEvent, callData: Bundle) {
        val id = callData.getString(CallkitConstants.EXTRA_CALLKIT_ID) ?: return
        for (wait in longArrayOf(1000, 5000)) Handler(Looper.getMainLooper()).postDelayed({
            // Still in the plugin's list: answered, or moved into the app.
            if (getDataActiveCalls(this).none { it.id == id }) CallkitConnection.find(id)?.markEnded()
        }, wait)
    }
}
