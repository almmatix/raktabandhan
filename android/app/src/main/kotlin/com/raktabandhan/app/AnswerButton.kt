package com.raktabandhan.app

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.os.Bundle
import android.util.AttributeSet
import android.widget.ImageView
import com.hiennv.flutter_callkit_incoming.CallkitConstants
import com.hiennv.flutter_callkit_incoming.CallkitEventCallback
import com.hiennv.flutter_callkit_incoming.CallkitIncomingBroadcastReceiver
import com.hiennv.flutter_callkit_incoming.CallkitNotificationService
import com.hiennv.flutter_callkit_incoming.FlutterCallkitIncomingPlugin
import com.hiennv.flutter_callkit_incoming.TransparentActivity
import com.hiennv.flutter_callkit_incoming.getDataActiveCalls

/**
 * Answer on the call plugin's ringing page (res/layout/activity_callkit_incoming.xml).
 * It does what the plugin's own click does, except asking for the phone's
 * PIN: that pad would cover the call the person has just answered.
 *
 * It also closes the page once its call no longer rings. The plugin (3.1.6)
 * tries to, but addresses that message so that it never arrives: the page
 * stayed 45 seconds, and Answer there took the old call, not the next one.
 */
@SuppressLint("AppCompatCustomView") // The plugin's page is a plain Activity.
class AnswerButton(context: Context, attrs: AttributeSet) : ImageView(context, attrs), CallkitEventCallback {
    private val page = context as Activity
    private val call: Bundle? get() = page.intent.getBundleExtra(CallkitConstants.EXTRA_CALLKIT_INCOMING_DATA)

    init {
        FlutterCallkitIncomingPlugin.registerEventCallback(this)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        closeIfOver() // it ended while Android was still opening the page
    }

    override fun onDetachedFromWindow() {
        FlutterCallkitIncomingPlugin.unregisterEventCallback(this)
        super.onDetachedFromWindow()
    }

    override fun onCallEvent(event: CallkitEventCallback.CallEvent, callData: Bundle) {
        post(::closeIfOver) // the plugin updates its list right after telling
    }

    private fun closeIfOver() {
        val id = call?.getString(CallkitConstants.EXTRA_CALLKIT_ID)
        if (getDataActiveCalls(context).none { it.id == id && !it.isAccepted }) page.finishAndRemoveTask()
    }

    override fun performClick(): Boolean {
        CallkitNotificationService.startServiceWithAction(page, CallkitConstants.ACTION_CALL_ACCEPT, call)
        page.startActivity(TransparentActivity.getIntent(page, CallkitConstants.ACTION_CALL_ACCEPT, call))
        page.finish()
        return true
    }
}

/** Decline on the same page: as the plugin's own click, but by [App.sendBroadcast], so that a busy phone doesn't ring on after it. */
@SuppressLint("AppCompatCustomView")
class DeclineButton(context: Context, attrs: AttributeSet) : ImageView(context, attrs) {
    override fun performClick(): Boolean {
        val page = context as Activity
        val call = page.intent.getBundleExtra(CallkitConstants.EXTRA_CALLKIT_INCOMING_DATA)
        page.applicationContext.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentDecline(page, call))
        page.finishAndRemoveTask()
        return true
    }
}
