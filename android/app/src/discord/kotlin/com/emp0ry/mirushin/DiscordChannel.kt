package com.emp0ry.mirushin

import android.app.Activity
import com.emp0ry.mirushin.discord.DiscordPresence
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal fun bindDiscord(activity: Activity, messenger: BinaryMessenger) {
    DiscordPresence.attach(activity)
    val channel = MethodChannel(messenger, "mirushin/discord")
    DiscordPresence.listener = object : DiscordPresence.Listener {
        override fun onUser(name: String) = channel.invokeMethod("user", name)
        override fun onRejected() = channel.invokeMethod("rejected", null)
    }
    channel.setMethodCallHandler { call, result ->
        when (call.method) {
            "signIn" -> DiscordPresence.signIn { tokens, failure ->
                result.reply(tokens, failure)
            }
            "refresh" -> DiscordPresence.refresh(call.arguments as String) { tokens, failure ->
                result.reply(tokens, failure)
            }
            "show" -> {
                DiscordPresence.show(call.argument<String>("token"), call.argument("activity")!!)
                result.success(null)
            }
            "clear" -> {
                DiscordPresence.clear()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}

private fun MethodChannel.Result.reply(
    tokens: DiscordPresence.Tokens?,
    failure: DiscordPresence.Failure?,
) {
    if (tokens != null) {
        success(
            mapOf(
                "access" to tokens.access,
                "refresh" to tokens.refresh,
                "expiresIn" to tokens.expiresIn,
            )
        )
    } else {
        error((failure ?: DiscordPresence.Failure.UNAVAILABLE).code, null, null)
    }
}
