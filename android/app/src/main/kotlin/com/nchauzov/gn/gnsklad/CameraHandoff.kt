package com.nchauzov.gn.gnsklad

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.camera.core.CameraState
import androidx.camera.lifecycle.ProcessCameraProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// CameraX binds the photo preview to the Activity, which outlives Flutter routes.
// ZXing opens the same camera separately. Detach this app's photo use cases
// before releasing their surface, and wait for the asynchronous close.
fun registerCameraHandoff(context: Context, messenger: BinaryMessenger) {
    val main = Handler(Looper.getMainLooper())
    MethodChannel(messenger, "gnsklad/camera").setMethodCallHandler { call, result ->
        if (call.method != "releasePhotos") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        val provider = ProcessCameraProvider.getInstance(context)
        val deadline = SystemClock.elapsedRealtime() + 3000L
        var detached = false
        fun checkClosed() {
            try {
                if (provider.isDone) {
                    val cameras = provider.get()
                    if (!detached) {
                        cameras.unbindAll()
                        detached = true
                    }
                    if (cameras.availableCameraInfos.all { info ->
                            val state = info.cameraState.value
                            state == null || state.type == CameraState.Type.CLOSED
                        }) {
                        result.success(null)
                        return
                    }
                }
                if (SystemClock.elapsedRealtime() >= deadline) {
                    result.error("busy", "CameraX is still closing", null)
                } else {
                    main.postDelayed(::checkClosed, 40L)
                }
            } catch (e: Exception) {
                result.error("camera", "CameraX release failed", null)
            }
        }
        checkClosed()
    }
}
