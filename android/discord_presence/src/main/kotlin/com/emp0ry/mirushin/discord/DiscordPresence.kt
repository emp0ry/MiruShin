package com.emp0ry.mirushin.discord

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import com.discord.socialsdk.DiscordSocialSdkInit

/** The official Discord Social SDK. Call every method on the main thread. */
object DiscordPresence {
    class Tokens(val access: String, val refresh: String, val expiresIn: Int)

    /** The names are the error codes of the Flutter channel. */
    enum class Failure(val code: String) {
        CANCELLED("cancelled"),
        REJECTED("rejected"),
        UNAVAILABLE("unavailable"),
    }

    interface Listener {
        fun onUser(name: String)
        fun onRejected()
    }

    private const val PUMP_INTERVAL_MS = 100L

    private val handler = Handler(Looper.getMainLooper())
    private val replies = mutableMapOf<Int, (Tokens?, Failure?) -> Unit>()
    private var nextRequest = 0
    private var pumping = false
    private var created = false
    var listener: Listener? = null

    fun attach(activity: Activity) {
        DiscordSocialSdkInit.setEngineActivity(activity)
        if (created) return
        System.loadLibrary("mirushin_discord")
        val info = activity.packageManager.getApplicationInfo(
            activity.packageName, PackageManager.GET_META_DATA
        )
        // Without the prefix Android would read the number as a float.
        val id = info.metaData.getString("com.emp0ry.mirushin.discord.APPLICATION_ID")!!
        nativeCreate(id.removePrefix("id:").toLong())
        created = true
    }

    fun signIn(reply: (Tokens?, Failure?) -> Unit) {
        nativeSignIn(remember(reply))
        pump()
    }

    fun refresh(token: String, reply: (Tokens?, Failure?) -> Unit) {
        nativeRefresh(remember(reply), token.toByteArray())
        pump()
    }

    /** `activity` has the same fields as the desktop Discord activity. */
    fun show(token: String?, activity: Map<*, *>) {
        val assets = activity["assets"] as? Map<*, *> ?: emptyMap<Any, Any>()
        val times = activity["timestamps"] as? Map<*, *> ?: emptyMap<Any, Any>()
        val fields = mutableListOf(
            activity["name"], activity["details"], activity["details_url"],
            activity["state"], activity["state_url"],
            assets["large_image"], assets["large_text"], assets["large_url"],
            assets["small_image"], assets["small_text"], assets["small_url"],
        )
        for (button in activity["buttons"] as? List<*> ?: emptyList<Any>()) {
            val values = button as Map<*, *>
            fields += values["label"]
            fields += values["url"]
        }
        nativeShow(
            token?.toByteArray(),
            (activity["type"] as Number).toInt(),
            Array(fields.size) { (fields[it] as? String).orEmpty().toByteArray() },
            (times["start"] as? Number)?.toLong() ?: 0,
            (times["end"] as? Number)?.toLong() ?: 0,
        )
        pump()
    }

    fun clear() {
        nativeClear()
        pump()
    }

    private fun remember(reply: (Tokens?, Failure?) -> Unit): Int {
        val request = nextRequest++
        replies[request] = reply
        return request
    }

    private fun pump() {
        if (pumping) return
        pumping = true
        handler.post(object : Runnable {
            override fun run() {
                if (nativePump()) {
                    handler.postDelayed(this, PUMP_INTERVAL_MS)
                } else {
                    pumping = false
                }
            }
        })
    }

    @JvmStatic
    private fun onTokens(
        request: Int, failure: Int, access: ByteArray, refresh: ByteArray, expiresIn: Int
    ) {
        val reply = replies.remove(request) ?: return
        if (failure == 0) {
            reply(Tokens(String(access), String(refresh), expiresIn), null)
        } else {
            reply(null, Failure.entries[failure - 1])
        }
    }

    @JvmStatic
    private fun onUser(name: ByteArray) {
        listener?.onUser(String(name))
    }

    @JvmStatic
    private fun onRejected() {
        listener?.onRejected()
    }

    @JvmStatic private external fun nativeCreate(applicationId: Long)
    @JvmStatic private external fun nativeSignIn(request: Int)
    @JvmStatic private external fun nativeRefresh(request: Int, token: ByteArray)
    @JvmStatic private external fun nativeShow(
        token: ByteArray?, type: Int, fields: Array<ByteArray>, start: Long, end: Long
    )
    @JvmStatic private external fun nativeClear()
    @JvmStatic private external fun nativePump(): Boolean
}
