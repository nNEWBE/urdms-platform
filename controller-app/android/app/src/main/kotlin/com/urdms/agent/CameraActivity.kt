package com.urdms.agent

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.os.Bundle
import android.widget.Toast

/**
 * Explicit consent & CAMERA permission activity for Android live camera viewing.
 * Runs while visible so Android 14+ lets [AgentService] activate the camera foreground service type.
 */
class CameraActivity : Activity() {
    private var answered = false
    private lateinit var sessionId: String
    private lateinit var viewer: String

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        sessionId = intent.getStringExtra("sessionId") ?: ""
        viewer = intent.getStringExtra("viewer") ?: "The administrator"
        val service = AgentService.instance
        if (sessionId.isBlank() || service == null) {
            finish()
            return
        }
        if (intent.getStringExtra("mode") == "allow") {
            allow()
        } else {
            ask()
        }
    }

    private fun ask() {
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("Camera access request")
            .setMessage("$viewer wants to view the live camera on this device.\n\nAllow camera streaming?")
            .setPositiveButton("Allow camera") { _, _ -> allow() }
            .setNegativeButton("Decline") { _, _ -> done(false) }
            .setOnCancelListener { done(false) }
            .show()
    }

    private fun allow() {
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            done(true)
        } else {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_CAMERA)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_CAMERA) return
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            Toast.makeText(this, "Camera permission denied", Toast.LENGTH_LONG).show()
        }
        done(granted)
    }

    private fun done(allowed: Boolean) {
        if (answered) return
        answered = true
        AgentService.instance?.onCameraConsent(sessionId, allowed)
        finish()
    }

    private companion object { const val REQ_CAMERA = 32 }
}
