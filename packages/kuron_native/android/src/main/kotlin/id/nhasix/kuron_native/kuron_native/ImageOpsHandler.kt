package id.nhasix.kuron_native.kuron_native

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import kotlin.math.roundToInt

/**
 * Native bitmap image operations running off the UI thread on [Dispatchers.IO].
 */
class ImageOpsHandler {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun dispose() {
        scope.cancel()
    }

    fun handleCompressImageFile(call: MethodCall, result: MethodChannel.Result) {
        val inputPath = call.argument<String>("inputPath")
        val outputPath = call.argument<String>("outputPath")
        if (inputPath.isNullOrBlank() || outputPath.isNullOrBlank()) {
            result.error("INVALID_ARGS", "inputPath and outputPath are required", null)
            return
        }
        val maxDimension = call.argument<Number>("maxDimension")?.toInt() ?: 1600
        val quality = call.argument<Number>("quality")?.toInt() ?: 85

        scope.launch {
            val ok = compressImageFile(inputPath, outputPath, maxDimension, quality)
            withContext(Dispatchers.Main) {
                result.success(ok)
            }
        }
    }

    fun handleBuildBubbleMosaicFile(call: MethodCall, result: MethodChannel.Result) {
        val inputPath = call.argument<String>("inputPath")
        val outputPath = call.argument<String>("outputPath")
        val rawBoxes = call.argument<List<Map<*, *>>>("boxes")
        if (inputPath.isNullOrBlank() || outputPath.isNullOrBlank() || rawBoxes == null) {
            result.error("INVALID_ARGS", "inputPath, outputPath, and boxes are required", null)
            return
        }
        val boxes = rawBoxes.map { map ->
            mapOf(
                "x" to ((map["x"] as? Number)?.toInt() ?: 0),
                "y" to ((map["y"] as? Number)?.toInt() ?: 0),
                "w" to ((map["w"] as? Number)?.toInt() ?: 0),
                "h" to ((map["h"] as? Number)?.toInt() ?: 0),
            )
        }
        val quality = call.argument<Number>("quality")?.toInt() ?: 85
        val capBytes = call.argument<Number>("capBytes")?.toInt() ?: (1024 * 1024)

        scope.launch {
            val ok = buildBubbleMosaicFile(inputPath, outputPath, boxes, quality, capBytes)
            withContext(Dispatchers.Main) {
                result.success(ok)
            }
        }
    }

    fun handleDecodeStaticPreviewFile(call: MethodCall, result: MethodChannel.Result) {
        val inputPath = call.argument<String>("inputPath")
        val outputPath = call.argument<String>("outputPath")
        if (inputPath.isNullOrBlank() || outputPath.isNullOrBlank()) {
            result.error("INVALID_ARGS", "inputPath and outputPath are required", null)
            return
        }
        val quality = call.argument<Number>("quality")?.toInt() ?: 85

        scope.launch {
            val ok = decodeStaticPreviewFile(inputPath, outputPath, quality)
            withContext(Dispatchers.Main) {
                result.success(ok)
            }
        }
    }

    fun compressImageFile(
        inputPath: String,
        outputPath: String,
        maxDimension: Int,
        quality: Int,
    ): Boolean {
        val inputFile = File(inputPath)
        if (!inputFile.exists() || !inputFile.isFile) return false

        var bitmap: Bitmap? = null
        return try {
            val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(inputPath, boundsOpts)
            val srcW = boundsOpts.outWidth
            val srcH = boundsOpts.outHeight
            if (srcW <= 0 || srcH <= 0) return false

            var sampleSize = 1
            if (maxDimension > 0) {
                val longest = maxOf(srcW, srcH)
                while (longest / (sampleSize * 2) >= maxDimension) {
                    sampleSize *= 2
                }
            }

            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            bitmap = BitmapFactory.decodeFile(inputPath, decodeOpts) ?: return false

            val longest = maxOf(bitmap.width, bitmap.height)
            if (maxDimension > 0 && longest > maxDimension) {
                val scale = maxDimension.toFloat() / longest.toFloat()
                val targetW = maxOf(1, (bitmap.width * scale).roundToInt())
                val targetH = maxOf(1, (bitmap.height * scale).roundToInt())
                val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
                if (scaled !== bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }

            writeBitmapJpegAtomically(bitmap, outputPath, quality)
        } catch (_: Throwable) {
            false
        } finally {
            bitmap?.recycle()
        }
    }

    fun buildBubbleMosaicFile(
        inputPath: String,
        outputPath: String,
        boxes: List<Map<String, Int>>,
        quality: Int,
        capBytes: Int,
    ): Boolean {
        if (boxes.isEmpty()) return false
        val inputFile = File(inputPath)
        if (!inputFile.exists() || !inputFile.isFile) return false

        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(inputPath, boundsOpts)
        val imgW = boundsOpts.outWidth
        val imgH = boundsOpts.outHeight
        if (imgW <= 0 || imgH <= 0) return false

        val crops = mutableListOf<Bitmap>()
        var regionDecoder: BitmapRegionDecoder? = null
        var fallbackBitmap: Bitmap? = null

        return try {
            regionDecoder = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    BitmapRegionDecoder.newInstance(inputPath)
                } else {
                    @Suppress("DEPRECATION")
                    BitmapRegionDecoder.newInstance(inputPath, false)
                }
            } catch (_: Throwable) {
                null
            }

            for (box in boxes) {
                val x = box["x"] ?: 0
                val y = box["y"] ?: 0
                val w = box["w"] ?: 0
                val h = box["h"] ?: 0
                if (w <= 0 || h <= 0) continue

                val padX = (w * 0.2f).roundToInt()
                val padY = (h * 0.2f).roundToInt()
                val left = (x - padX).coerceIn(0, imgW - 1)
                val top = (y - padY).coerceIn(0, imgH - 1)
                val right = (x + w + padX).coerceIn(left + 1, imgW)
                val bottom = (y + h + padY).coerceIn(top + 1, imgH)
                val cropW = right - left
                val cropH = bottom - top
                if (cropW <= 0 || cropH <= 0) continue

                var cropped: Bitmap? = regionDecoder?.let { decoder ->
                    try {
                        decoder.decodeRegion(Rect(left, top, right, bottom), BitmapFactory.Options())
                    } catch (_: Throwable) {
                        null
                    }
                }

                if (cropped == null) {
                    if (fallbackBitmap == null) {
                        fallbackBitmap = BitmapFactory.decodeFile(inputPath) ?: return false
                    }
                    cropped = Bitmap.createBitmap(fallbackBitmap, left, top, cropW, cropH)
                }

                val scaled = Bitmap.createScaledBitmap(cropped, cropW * 2, cropH * 2, true)
                if (scaled !== cropped) {
                    cropped.recycle()
                }
                crops.add(scaled)
            }

            if (crops.isEmpty()) return false

            val leftMargin = 56
            val gap = 10
            val labelAllowance = 40
            val topOffset = 20

            val maxCropWidth = crops.maxOf { it.width }
            val canvasWidth = leftMargin + maxCropWidth
            val rowHeights = crops.map { maxOf(it.height + topOffset, labelAllowance) }
            val canvasHeight = rowHeights.sum() + (crops.size - 1) * gap

            var mosaic = Bitmap.createBitmap(canvasWidth, canvasHeight, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(mosaic)
                canvas.drawColor(Color.WHITE)

                val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.RED
                    textSize = 28f
                    isFakeBoldText = true
                }

                var y = 0
                for (i in crops.indices) {
                    val crop = crops[i]
                    val dstY = y + topOffset
                    canvas.drawText("${i + 1}", 12f, (y + 34).toFloat(), textPaint)
                    canvas.drawBitmap(crop, leftMargin.toFloat(), dstY.toFloat(), null)
                    y += rowHeights[i] + gap
                }

                val clampedQuality = quality.coerceIn(1, 100)
                var encoded = compressJpegBytes(mosaic, clampedQuality) ?: return false

                if (capBytes > 0) {
                    var pass = 0
                    while (encoded.size > capBytes && pass < 12) {
                        val nextW = (mosaic.width * 0.85f).roundToInt()
                        val nextH = (mosaic.height * 0.85f).roundToInt()
                        if (nextW < 64 || nextH < 64) break
                        val downscaled = Bitmap.createScaledBitmap(mosaic, nextW, nextH, true)
                        if (downscaled !== mosaic) {
                            mosaic.recycle()
                            mosaic = downscaled
                        }
                        encoded = compressJpegBytes(mosaic, clampedQuality) ?: return false
                        pass++
                    }
                }

                writeBytesAtomically(encoded, outputPath)
            } finally {
                mosaic.recycle()
            }
        } catch (_: Throwable) {
            false
        } finally {
            regionDecoder?.recycle()
            fallbackBitmap?.recycle()
            for (crop in crops) {
                if (!crop.isRecycled) {
                    crop.recycle()
                }
            }
        }
    }

    fun decodeStaticPreviewFile(
        inputPath: String,
        outputPath: String,
        quality: Int,
    ): Boolean {
        val inputFile = File(inputPath)
        if (!inputFile.exists() || !inputFile.isFile) return false

        var bitmap: Bitmap? = null
        return try {
            bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val source = ImageDecoder.createSource(inputFile)
                ImageDecoder.decodeBitmap(source) { decoder, _, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                BitmapFactory.decodeFile(inputPath)
            } ?: return false

            writeBitmapJpegAtomically(bitmap, outputPath, quality)
        } catch (_: Throwable) {
            false
        } finally {
            bitmap?.recycle()
        }
    }

    private fun compressJpegBytes(bitmap: Bitmap, quality: Int): ByteArray? {
        val baos = ByteArrayOutputStream()
        val ok = bitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(1, 100), baos)
        return if (ok) baos.toByteArray() else null
    }

    private fun writeBitmapJpegAtomically(bitmap: Bitmap, outputPath: String, quality: Int): Boolean {
        val outputFile = File(outputPath)
        outputFile.parentFile?.mkdirs()
        val partFile = File(outputFile.parentFile, "${outputFile.name}.part")
        return try {
            val ok = FileOutputStream(partFile).use { out ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(1, 100), out)
            }
            if (!ok) {
                partFile.delete()
                return false
            }
            if (outputFile.exists()) {
                outputFile.delete()
            }
            if (!partFile.renameTo(outputFile)) {
                partFile.delete()
                return false
            }
            true
        } catch (_: Throwable) {
            partFile.delete()
            false
        }
    }

    private fun writeBytesAtomically(bytes: ByteArray, outputPath: String): Boolean {
        val outputFile = File(outputPath)
        outputFile.parentFile?.mkdirs()
        val partFile = File(outputFile.parentFile, "${outputFile.name}.part")
        return try {
            FileOutputStream(partFile).use { out ->
                out.write(bytes)
                out.flush()
            }
            if (outputFile.exists()) {
                outputFile.delete()
            }
            if (!partFile.renameTo(outputFile)) {
                partFile.delete()
                return false
            }
            true
        } catch (_: Throwable) {
            partFile.delete()
            false
        }
    }
}
