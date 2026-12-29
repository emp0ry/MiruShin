package com.emp0ry.mirushin

import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CoroutineScope

@Suppress("UNUSED_PARAMETER")
internal class AndroidUpdateBridge(activity: FlutterActivity, scope: CoroutineScope) {
    fun bind(messenger: BinaryMessenger) = Unit
    fun unbind() = Unit
    fun onForeground() = Unit
    fun onActivityResult(requestCode: Int) = Unit
}
