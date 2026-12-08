package com.urdms.agent

import android.app.Activity
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle

/** Shows Android's own screen-capture consent dialog and hands the result to AgentService. */
class ProjectionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val mpm = getSystemService(MediaProjectionManager::class.java)
        @Suppress("DEPRECATION")
        startActivityForResult(mpm.createScreenCaptureIntent(), 7)
    }

    @Deprecated("Activity result API kept simple on purpose")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val sid = intent.getStringExtra("sessionId")
        startService(Intent(this, AgentService::class.java).apply {
            action = AgentService.ACTION_PROJECTION_RESULT
            putExtra("sessionId", sid)
            putExtra("resultCode", resultCode)
            putExtra("data", data)
        })
        finish()
    }
}
