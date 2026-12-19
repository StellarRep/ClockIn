package com.clockin.clockin

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.clockin.clockin/device"

    private var deviceChannel: MethodChannel? = null
    private var pendingInvite: String? = null
    private var inviteListenerReady = false

    private fun inviteUri(intent: Intent): String? {
        val uri = intent.data ?: return null
        return if (intent.action == Intent.ACTION_VIEW &&
            uri.scheme == "clockin-stellar" && uri.host == "invite") uri.toString() else null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val invite = inviteUri(intent) ?: return
        if (inviteListenerReady) deviceChannel?.invokeMethod("stellarInvite", invite)
        else pendingInvite = invite
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        deviceChannel = channel
        pendingInvite = inviteUri(intent)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeStellarInvite" -> {
                    inviteListenerReady = true
                    result.success(pendingInvite)
                    pendingInvite = null
                }
                "shareText" -> {
                    val text = call.arguments as? String
                    if (text.isNullOrBlank()) {
                        result.error("invalid_share", "Share text is missing.", null)
                    } else {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                        }
                        startActivity(Intent.createChooser(send, null))
                        result.success(null)
                    }
                }
                "isSeekerDevice" -> {
                    val model = Build.MODEL ?: ""
                    val brand = Build.BRAND ?: ""
                    val manufacturer = Build.MANUFACTURER ?: ""

                    val isModelSeeker = model.contains("Seeker", ignoreCase = true)
                    val isBrandSolana = brand.contains("Solana", ignoreCase = true) || manufacturer.contains("Solana", ignoreCase = true)

                    var hasSeedVault = false
                    try {
                        hasSeedVault = packageManager.hasSystemFeature("com.solanamobile.seedvault")
                    } catch (e: Exception) {
                        // ignore
                    }

                    val isSeeker = isModelSeeker || isBrandSolana || hasSeedVault
                    result.success(isSeeker)
                }
                "getDeviceInfo" -> {
                    val model = Build.MODEL ?: ""
                    val brand = Build.BRAND ?: ""
                    val manufacturer = Build.MANUFACTURER ?: ""
                    var hasSeedVault = false
                    try {
                        hasSeedVault = packageManager.hasSystemFeature("com.solanamobile.seedvault")
                    } catch (e: Exception) {
                        // ignore
                    }
                    val isSeeker = model.contains("Seeker", ignoreCase = true) ||
                                   brand.contains("Solana", ignoreCase = true) ||
                                   manufacturer.contains("Solana", ignoreCase = true) ||
                                   hasSeedVault
                    val info = mapOf(
                        "model" to model,
                        "brand" to brand,
                        "manufacturer" to manufacturer,
                        "hasSeedVault" to hasSeedVault,
                        "isSeeker" to isSeeker
                    )
                    result.success(info)
                }
                else -> result.notImplemented()
            }
        }
    }
}
