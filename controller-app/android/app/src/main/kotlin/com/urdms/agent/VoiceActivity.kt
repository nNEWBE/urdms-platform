package com.urdms.agent

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.os.Bundle
import android.widget.Toast

/**
 * Voice-call consent on the device. A viewer's voice already plays; this asks the person holding the phone
 * whether the viewer may hear them, and only "Allow" opens the microphone. It also requests the RECORD_AUDIO
 * permission when needed.
 *
 * The mic is attached while this activity is on screen, because Android only lets a foreground service start
 * using the microphone while the app is visible.
 *
 * Extras: "viewer" (name), "mode" = "ask" (show Allow / Keep my mic off) or "allow" (the user already tapped
 * "Allow mic" / "Turn my mic on" in the notification).
 */
class VoiceActivity : Activity() {
    private var answered = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val service = AgentService.instance
        if (service == null || !service.voiceCallActive) { finish(); return }
        if (intent.getStringExtra("mode") == "allow") allow() else ask(intent.getStringExtra("viewer") ?: "The viewer")
    }

    private fun ask(viewer: String) {
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("Voice call")
            .setMessage("$viewer started a voice call. You can hear them through this phone's speaker.\n\nLet them hear you?")
            .setPositiveButton("Allow mic") { _, _ -> allow() }
            .setNegativeButton("Keep my mic off") { _, _ -> done(false) }
            // Dismissing is a "no": the call goes on, the microphone stays off.
            .setOnCancelListener { done(false) }
            .show()
    }

    private fun allow() {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) done(true)
        else requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_MIC) return
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        if (!granted) Toast.makeText(this, "Microphone permission denied - the viewer cannot hear you", Toast.LENGTH_LONG).show()
        done(granted)
    }

    private fun done(micOn: Boolean) {
        if (answered) return
        answered = true
        AgentService.instance?.userMic(micOn)
        finish()
    }

    private companion object { const val REQ_MIC = 31 }
}
