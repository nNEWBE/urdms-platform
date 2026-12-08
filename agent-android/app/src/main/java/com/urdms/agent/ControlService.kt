package com.urdms.agent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Injects taps, swipes, global actions and text. Android only allows this through an
 * AccessibilityService that the user explicitly enables in system settings.
 */
class ControlService : AccessibilityService() {
    companion object {
        @Volatile var instance: ControlService? = null
        /** Package of the app currently in the foreground (from window-change events), for monitoring. */
        @Volatile var foregroundPackage: String? = null
        private val IGNORED = setOf("com.android.systemui")
    }

    override fun onServiceConnected() { instance = this }
    override fun onUnbind(intent: android.content.Intent?): Boolean { instance = null; foregroundPackage = null; return super.onUnbind(intent) }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg in IGNORED || pkg.contains("inputmethod") || pkg.endsWith(".ime")) return
        foregroundPackage = pkg
    }
    override fun onInterrupt() {}

    /** Tap (same start/end) or swipe, in screen pixels. */
    fun gesture(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long) {
        val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        val stroke = GestureDescription.StrokeDescription(path, 0, durationMs.coerceIn(1, 3000))
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun global(action: String) {
        when (action) {
            "back", "esc" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home", "win", "show_desktop" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents", "alt_tab", "task_manager" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "quick_settings" -> performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)
            "power" -> performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
            "lock" -> lockScreen()
        }
    }

    /** Locks the screen (Android 9+). Returns false when the OS does not support it. */
    fun lockScreen(): Boolean =
        if (android.os.Build.VERSION.SDK_INT >= 28) performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN) else false

    /** Appends text to (or deletes from) the focused input field. */
    fun text(s: String?, backspace: Boolean = false) {
        val node = rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return
        val cur = node.text?.toString() ?: ""
        val next = if (backspace) cur.dropLast(1) else cur + (s ?: "")
        val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, next) }
        node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }
}
