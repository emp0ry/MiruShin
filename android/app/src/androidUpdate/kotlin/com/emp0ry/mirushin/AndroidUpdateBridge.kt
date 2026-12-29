package com.emp0ry.mirushin

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.security.MessageDigest

class AndroidUpdateFileProvider : FileProvider()

internal class AndroidUpdateBridge(
    private val activity: FlutterActivity,
    private val scope: CoroutineScope,
) {
    private companion object {
        const val CHANNEL = "mirushin/android_update"
        const val CACHE_DIRECTORY = "mirushin-updates"
        const val APK_TYPE = "application/vnd.android.package-archive"
        const val UNKNOWN_APP_SOURCES_REQUEST = 0x4D61
        const val INSTALLER_REQUEST = 0x4D62

        // Release signing certificate checked in .github/workflows/build-android.yml.
        const val RELEASE_SIGNER = "f09a3e1de4742ae892f1d15d065266ee984ca78f6d79dd681c438c6ba9bf7fbb"
        val DIGEST = Regex("[0-9a-f]{64}")
    }

    private class InstallRequest(
        val sha256: String,
        val version: String,
        val result: MethodChannel.Result,
    )

    private class InstallFailure(val code: String, message: String) : Exception(message)
    private enum class PermissionScreen { CLOSED, OPEN, RETURNED }

    private var channel: MethodChannel? = null
    private var request: InstallRequest? = null
    private var verification: Job? = null
    private var permissionScreen = PermissionScreen.CLOSED
    private var installerOpen = false

    fun bind(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, CHANNEL).also {
            it.setMethodCallHandler(::handleCall)
        }
    }

    fun unbind() {
        channel?.setMethodCallHandler(null)
        channel = null
        verification?.cancel()
        complete(InstallFailure("background", "The update was interrupted."))
        installerOpen = false
    }

    fun onForeground() {
        val pending = request ?: return
        if (permissionScreen == PermissionScreen.RETURNED && isForeground()) {
            permissionScreen = PermissionScreen.CLOSED
            verifyAndLaunch(pending, returningFromSettings = true)
        }
    }

    fun onActivityResult(requestCode: Int) {
        when (requestCode) {
            UNKNOWN_APP_SOURCES_REQUEST -> {
                if (permissionScreen == PermissionScreen.OPEN) {
                    permissionScreen = PermissionScreen.RETURNED
                    onForeground()
                }
            }
            INSTALLER_REQUEST -> installerOpen = false
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "install") {
            result.notImplemented()
            return
        }
        if (!isForeground()) {
            result.error("background", "Open MiruShin to install the update.", null)
            return
        }
        if (request != null || installerOpen) {
            result.error("unavailable", "An update is already in progress.", null)
            return
        }
        val arguments = call.arguments as? Map<*, *>
        val sha256 = arguments?.get("sha256") as? String
        val version = arguments?.get("version") as? String
        if (sha256 == null || !DIGEST.matches(sha256) || version.isNullOrBlank()) {
            result.error("invalid_apk", "The update metadata is invalid.", null)
            return
        }
        val pending = InstallRequest(sha256, version, result)
        request = pending
        verifyAndLaunch(pending, returningFromSettings = false)
    }

    private fun verifyAndLaunch(pending: InstallRequest, returningFromSettings: Boolean) {
        verification = scope.launch {
            try {
                if (returningFromSettings && !canInstall()) throw permissionDenied()
                val apk = withContext(Dispatchers.IO) { verifiedApk(pending) }
                if (!isForeground()) {
                    throw InstallFailure("background", "Open MiruShin to install the update.")
                }
                if (!canInstall()) {
                    if (returningFromSettings) throw permissionDenied()
                    openPermissionScreen()
                } else {
                    openInstaller(apk)
                    complete()
                }
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: InstallFailure) {
                complete(failure)
            } catch (_: IOException) {
                complete(invalidApk())
            } catch (_: Exception) {
                complete(InstallFailure("unavailable", "Android could not open the update installer."))
            }
        }
    }

    private fun complete(failure: InstallFailure? = null) {
        val pending = request ?: return
        request = null
        verification = null
        permissionScreen = PermissionScreen.CLOSED
        if (failure == null) {
            pending.result.success(null)
        } else {
            pending.result.error(failure.code, failure.message, null)
        }
    }

    private fun isForeground(): Boolean =
        activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
            activity.hasWindowFocus() && !activity.isFinishing && !activity.isInPictureInPictureMode

    private fun canInstall(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            activity.packageManager.canRequestPackageInstalls()

    private fun openPermissionScreen() {
        val settings = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.fromParts("package", activity.packageName, null),
        )
        startSystemActivity(settings, UNKNOWN_APP_SOURCES_REQUEST)
        permissionScreen = PermissionScreen.OPEN
    }

    @Suppress("DEPRECATION")
    private fun openInstaller(apk: File) {
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
        val install = Intent(Intent.ACTION_INSTALL_PACKAGE).apply {
            setDataAndType(uri, APK_TYPE)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra(Intent.EXTRA_RETURN_RESULT, true)
        }
        startSystemActivity(install, INSTALLER_REQUEST)
        installerOpen = true
    }

    @Suppress("DEPRECATION")
    private fun startSystemActivity(intent: Intent, requestCode: Int) {
        val flags = PackageManager.MATCH_DEFAULT_ONLY or PackageManager.MATCH_SYSTEM_ONLY
        val handler = activity.packageManager.queryIntentActivities(intent, flags)
            .firstOrNull()?.activityInfo ?: throw ActivityNotFoundException()
        intent.setClassName(handler.packageName, handler.name)
        activity.startActivityForResult(intent, requestCode)
    }

    @Suppress("DEPRECATION")
    private suspend fun verifiedApk(pending: InstallRequest): File {
        val directory = File(activity.cacheDir.canonicalFile, CACHE_DIRECTORY)
        val apk = File(directory, "${pending.sha256}.apk")
        if (apk.canonicalFile != apk || !apk.isFile || apkSha256(apk) != pending.sha256) {
            throw invalidApk()
        }

        val packages = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val installed = packages.getPackageInfo(activity.packageName, flags)
        // Older archive parsers verify certificates only when GET_SIGNATURES is set.
        val archiveFlags = flags or PackageManager.GET_SIGNATURES
        val candidate = packages.getPackageArchiveInfo(apk.path, archiveFlags) ?: throw invalidApk()
        if (candidate.packageName != installed.packageName ||
            candidate.versionName != pending.version ||
            versionCode(candidate) <= versionCode(installed) ||
            !isReleaseSigned(installed) || !isReleaseSigned(candidate)
        ) {
            throw invalidApk()
        }
        return apk
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun isReleaseSigned(info: PackageInfo): Boolean {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners
        } else {
            info.signatures
        }
        val signer = signatures?.singleOrNull() ?: return false
        val digest = MessageDigest.getInstance("SHA-256").digest(signer.toByteArray())
        return digest.toHex() == RELEASE_SIGNER
    }

    private suspend fun apkSha256(apk: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        apk.inputStream().use { input ->
            while (true) {
                currentCoroutineContext().ensureActive()
                val read = input.read(buffer)
                if (read == -1) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().toHex()
    }

    private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }

    private fun invalidApk() = InstallFailure("invalid_apk", "The downloaded APK failed verification.")

    private fun permissionDenied() =
        InstallFailure("permission_denied", "Android did not allow MiruShin to install updates.")
}
