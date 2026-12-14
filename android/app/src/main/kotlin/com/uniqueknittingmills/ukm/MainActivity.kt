package com.uniqueknittingmills.ukm

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var photoResult: MethodChannel.Result? = null
    private val photoRequest = 7281
    private var cameraCapture = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ukm/operator-photo")
            .setMethodCallHandler { call, result ->
                if (call.method != "pick" && call.method != "capture") {
                    result.notImplemented()
                } else if (photoResult != null) {
                    result.error("busy", "A photo selection is already open.", null)
                } else {
                    photoResult = result
                    cameraCapture = call.method == "capture"
                    val intent = if (cameraCapture) Intent(MediaStore.ACTION_IMAGE_CAPTURE) else Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "image/*"
                        putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/jpeg", "image/png"))
                    }
                    try {
                        startActivityForResult(intent, photoRequest)
                    } catch (error: Exception) {
                        photoResult = null
                        result.error("unavailable", if (cameraCapture) "Camera capture is unavailable. Check camera permissions." else "The photo picker is unavailable.", null)
                    }
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != photoRequest) return
        val result = photoResult ?: return
        photoResult = null
        if (cameraCapture) {
            if (resultCode != Activity.RESULT_OK) { result.success(null); return }
            @Suppress("DEPRECATION")
            val image = data?.extras?.get("data") as? Bitmap
            if (image == null) { result.error("camera", "The camera did not return a photo.", null); return }
            val output = java.io.ByteArrayOutputStream()
            image.compress(Bitmap.CompressFormat.JPEG, 90, output)
            result.success(output.toByteArray())
            return
        }
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        try {
            val bytes = contentResolver.openInputStream(uri)?.use { stream ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val count = stream.read(buffer)
                    if (count < 0) break
                    output.write(buffer, 0, count)
                    if (output.size() > 2 * 1024 * 1024) {
                        throw IllegalArgumentException("Choose a photo up to 2 MB.")
                    }
                }
                output.toByteArray()
            }
            result.success(bytes)
        } catch (error: Exception) {
            result.error("photo", error.message ?: "The photo could not be opened.", null)
        }
    }
}
