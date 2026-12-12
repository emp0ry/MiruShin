package com.emp0ry.mirushin

import android.app.Activity
import com.google.android.play.agesignals.AgeSignalsAccessRequest
import com.google.android.play.agesignals.AgeSignalsManagerFactory
import com.google.android.play.agesignals.AgeSignalsRequest
import com.google.android.play.agesignals.ApplicableAgeFeaturesRequest
import com.google.android.play.agesignals.model.AgeRangeSource
import com.google.android.play.agesignals.model.AgeSignalsStatus
import com.google.android.play.agesignals.model.ApplicableAgeFeature
import com.google.android.play.agesignals.model.SignificantChangeStatus
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal fun bindPlatformAge(activity: Activity, messenger: BinaryMessenger) {
    val manager = AgeSignalsManagerFactory.create(activity.applicationContext)
    var lastRestricted: String? = null
    MethodChannel(messenger, "mirushin/age_assurance").setMethodCallHandler { call, result ->
        if (call.method != "status" && call.method != "request") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        fun loadBand(required: Boolean) {
            manager.checkAgeSignals(AgeSignalsRequest.builder().build())
                .addOnSuccessListener { signal ->
                    val lower = signal.ageLower()
                    val upper = signal.ageUpper()
                    val source = signal.ageRangeSource()
                    val approval = signal.significantChangeStatus()
                    val band = when {
                        approval == SignificantChangeStatus.PENDING ||
                            approval == SignificantChangeStatus.DECLINED -> "verification-required"
                        upper != null && upper < 18 -> "under18"
                        lower != null && lower >= 18 && source in
                            setOf(AgeRangeSource.TIER_C, AgeRangeSource.TIER_D) -> "adult-confirmed"
                        lower != null && lower >= 18 -> "adult-declared"
                        required -> "verification-required"
                        else -> lastRestricted
                    }
                    lastRestricted = band?.takeIf { it == "under18" || it == "verification-required" }
                    result.success(band)
                }
                .addOnFailureListener {
                    result.success(lastRestricted ?: if (required) "verification-required" else null)
                }
        }
        manager.getApplicableAgeFeatures(ApplicableAgeFeaturesRequest.builder().build())
            .addOnSuccessListener { value ->
                val required = value.features().contains(ApplicableAgeFeature.MANDATORY_SHARING)
                if (call.method == "status") {
                    loadBand(required)
                } else {
                    val access = AgeSignalsAccessRequest.builder().setActivity(activity).build()
                    manager.requestAgeSignalsAccess(access)
                        .addOnSuccessListener { response ->
                            when (response.ageSignalsStatus()) {
                                AgeSignalsStatus.SHARED -> loadBand(required)
                                AgeSignalsStatus.VERIFICATION_REQUIRED -> {
                                    lastRestricted = "verification-required"
                                    result.success(lastRestricted)
                                }
                                else -> result.success(
                                    lastRestricted ?: if (required) "verification-required" else null
                                )
                            }
                        }
                        .addOnFailureListener {
                            result.success(lastRestricted ?: if (required) "verification-required" else null)
                        }
                }
            }
            .addOnFailureListener { result.success(lastRestricted) }
    }
}
