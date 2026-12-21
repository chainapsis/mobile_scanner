package dev.steenbakker.mobile_scanner

import android.graphics.Bitmap
import android.graphics.Point
import android.graphics.Rect
import androidx.camera.core.ImageProxy
import dev.steenbakker.mobile_scanner.objects.BarcodeFormats
import zxingcpp.BarcodeReader

data class DecodedBarcode(
    val format: Int,
    val rawBytes: ByteArray?,
    val rawValue: String?,
    val cornerPoints: List<Point>,
)

interface BarcodeDecoder {
    fun read(image: ImageProxy): List<DecodedBarcode>
    fun read(bitmap: Bitmap, rotationDegrees: Int = 0): List<DecodedBarcode>
    fun close() = Unit
}

internal class ZxingBarcodeDecoder(
    options: BarcodeReader.Options,
    private val binary: Boolean = false,
) : BarcodeDecoder {
    private val reader = BarcodeReader(options)

    override fun read(image: ImageProxy): List<DecodedBarcode> =
        reader.read(image).map { it.toDecodedBarcode() }

    override fun read(bitmap: Bitmap, rotationDegrees: Int): List<DecodedBarcode> =
        reader.read(
            bitmap,
            cropRect = Rect(0, 0, bitmap.width, bitmap.height),
            rotation = rotationDegrees,
        ).map { it.toDecodedBarcode() }

    private fun BarcodeReader.Result.toDecodedBarcode() = DecodedBarcode(
        format = BarcodeFormats.rawValueFor(format),
        rawBytes = bytes,
        rawValue = if (binary) null else text,
        cornerPoints = listOf(
            position.topLeft,
            position.topRight,
            position.bottomRight,
            position.bottomLeft,
        ),
    )
}

/** Shared by camera frames and analyzeImage so both accept either QR polarity. */
internal fun buildBarcodeScannerOptions(formats: List<Int>?): BarcodeReader.Options =
    BarcodeReader.Options(
        formats = formats
            ?.mapNotNull { BarcodeFormats.fromRawValue(it).zxingFormat }
            ?.toSet()
            ?: emptySet(),
        tryHarder = true,
        tryRotate = true,
        // This adds an inverted decode attempt; it does not alter the preview or
        // returned image. Keep normal and white-on-black QR codes readable even
        // when callers leave the legacy invertImage flag at its default false.
        tryInvert = true,
        tryDownscale = true,
    )
