package com.emp0ry.mirushin.widgets

import android.content.BroadcastReceiver
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.github.dart_lang.jni.JniPlugin
import com.github.dart_lang.jni_flutter.JniFlutterPlugin
import com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin
import com.tekartik.sqflite.SqflitePlugin
import dev.fluttercommunity.plus.packageinfo.PackageInfoPlugin
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin

// The receiver, engine lifecycle and channel callbacks run on the main thread.
// Only the serialized snapshot writer needs to check cancellation from another thread.
internal class WidgetRefresh private constructor(
    private val broadcast: BroadcastReceiver.PendingResult,
) : MethodChannel.Result {
    @Volatile var finished = false
        private set
    private val main = Handler(Looper.getMainLooper())
    private val timeout = Runnable { finish() }
    private var engine: FlutterEngine? = null

    private fun start(context: Context) {
        // Keep goAsync bounded, including Flutter startup and all Dart work.
        main.postDelayed(timeout, 9_000)
        val app = appChannel
        if (app != null) {
            app.invokeMethod("refresh", null, this)
            return
        }
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(context)
        loader.ensureInitializationCompleteAsync(context, null, main) {
            if (finished) return@ensureInitializationCompleteAsync
            runCatching {
                // No Activity or generated UI/media plugins. path_provider_android
                // obtains the application context through jni_flutter.
                val background = FlutterEngine(context, null, false)
                engine = background
                with(background.plugins) {
                    add(JniPlugin())
                    add(JniFlutterPlugin())
                    add(SharedPreferencesPlugin())
                    add(FlutterSecureStoragePlugin())
                    add(SqflitePlugin())
                    add(PackageInfoPlugin())
                }
                val dart = background.dartExecutor
                HomeWidgets.bind(context, dart.binaryMessenger, this)
                dart.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "refreshHomeWidgets")
                )
            }.onFailure(::failed)
        }
    }

    // Dart publishes via update before reporting completion. A failed or timed-out
    // refresh leaves the last snapshot and the launcher's existing views in place.
    fun complete(saved: Boolean) {
        if (finished) return
        if (!saved) Log.w("MiruWidgets", "No fresh widget snapshot")
        // Let the channel return its reply before destroying a background engine.
        main.post { finish() }
    }

    override fun success(result: Any?) = complete(result == true)
    override fun error(code: String, message: String?, details: Any?) = finish()
    override fun notImplemented() = finish()

    private fun failed(error: Throwable) {
        Log.w("MiruWidgets", "Refresh unavailable: " + error.javaClass.simpleName)
        finish()
    }

    private fun finish() {
        if (finished) return
        finished = true
        main.removeCallbacks(timeout)
        active = null
        try {
            engine?.destroy()
        } catch (error: Exception) {
            Log.w("MiruWidgets", "Engine shutdown failed: " + error.javaClass.simpleName)
        } finally {
            broadcast.finish()
        }
    }

    companion object {
        const val ACTION = "com.emp0ry.mirushin.widgets.REFRESH"
        private var appMessenger: BinaryMessenger? = null
        private var appChannel: MethodChannel? = null
        private var active: WidgetRefresh? = null

        fun attach(messenger: BinaryMessenger, channel: MethodChannel) {
            active?.finish()
            appChannel?.setMethodCallHandler(null)
            appMessenger = messenger
            appChannel = channel
        }

        fun detach(messenger: BinaryMessenger) {
            if (appMessenger !== messenger) return
            active?.finish()
            appChannel?.setMethodCallHandler(null)
            appChannel = null
            appMessenger = null
        }

        fun request(context: Context, result: BroadcastReceiver.PendingResult) {
            // One snapshot updates all pinned instances, even across providers.
            if (active != null) return result.finish()
            val refresh = WidgetRefresh(result)
            active = refresh
            runCatching { refresh.start(context) }.onFailure(refresh::failed)
        }
    }
}
