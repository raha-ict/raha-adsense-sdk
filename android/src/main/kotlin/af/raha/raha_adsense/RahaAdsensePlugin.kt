package af.raha.raha_adsense

import android.content.Context
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.IntegrityServiceException
import com.google.android.play.core.integrity.IntegrityTokenRequest
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Asks Play Integrity for a token proving this is the genuine installed app. */
class RahaAdsensePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "raha_adsense/play_integrity")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "requestToken") {
            result.notImplemented()
            return
        }
        val nonce = call.argument<String>("nonce")
        // A Dart int arrives as Integer or Long depending on its size.
        val project = call.argument<Number>("cloudProjectNumber")?.toLong()
        if (nonce == null || project == null) {
            result.error("bad_arguments", "nonce and cloudProjectNumber are required", null)
            return
        }
        try {
            IntegrityManagerFactory.create(context)
                .requestIntegrityToken(
                    IntegrityTokenRequest.builder()
                        .setNonce(nonce)
                        .setCloudProjectNumber(project)
                        .build(),
                )
                .addOnSuccessListener { result.success(it.token()) }
                .addOnFailureListener { fail(result, it) }
        } catch (error: Exception) {
            fail(result, error)
        }
    }

    private fun fail(result: MethodChannel.Result, error: Exception) {
        val reason = (error as? IntegrityServiceException)?.errorCode?.toString()
            ?: error.javaClass.simpleName
        result.error("integrity_failed", reason, null)
    }
}
