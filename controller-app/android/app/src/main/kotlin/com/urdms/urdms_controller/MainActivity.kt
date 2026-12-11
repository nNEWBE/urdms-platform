package com.urdms.urdms_controller

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/** The URDMS console (Flutter). */
class MainActivity : FlutterActivity() {
    private var share: ShareBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        share = ShareBridge(this, flutterEngine.dartExecutor.binaryMessenger).also { it.handleIntent(intent) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        share?.handleIntent(intent)
    }
}
