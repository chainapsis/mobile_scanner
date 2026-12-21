package dev.steenbakker.mobile_scanner

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Runs the real bundled JNI decoder, not a mock. */
class BarcodeDecoderInstrumentedTest {
    private val payload = "mobile-scanner polarity regression"

    private fun fixture(): Bitmap = InstrumentationRegistry.getInstrumentation()
        .context.assets.open("qr-normal.png").use { BitmapFactory.decodeStream(it)!! }

    private fun inverted(source: Bitmap): Bitmap {
        val pixels = IntArray(source.width * source.height)
        source.getPixels(pixels, 0, source.width, 0, 0, source.width, source.height)
        for (i in pixels.indices) pixels[i] = pixels[i] xor 0x00ffffff
        return Bitmap.createBitmap(pixels, source.width, source.height, Bitmap.Config.ARGB_8888)
    }

    @Test
    fun binaryResultsPreserveAllOctetsWithoutTextFields() {
        val bitmap = InstrumentationRegistry.getInstrumentation()
            .context.assets.open("qr-octets.png").use { BitmapFactory.decodeStream(it)!! }
        val decoder = ZxingBarcodeDecoder(buildBarcodeScannerOptions(listOf(256)), binary = true)
        try {
            val result = decoder.read(bitmap).single()
            val event = result.data
            assertArrayEquals(ByteArray(256) { it.toByte() }, event["rawBytes"] as ByteArray)
            assertNull(event["rawValue"])
            assertNull(event["displayValue"])
        } finally {
            decoder.close()
            bitmap.recycle()
        }
    }

    @Test
    fun decodesBothPolaritiesAndRotationsWithoutChangingInput() {
        val normal = fixture()
        val inverse = inverted(normal)
        try {
            // null covers analyzeImage's default formats; QR-only covers Vizor's camera.
            for (formats in listOf(null, listOf(256))) {
                val decoder = ZxingBarcodeDecoder(buildBarcodeScannerOptions(formats))
                for (bitmap in listOf(normal, inverse)) {
                    val before = bitmap.copy(Bitmap.Config.ARGB_8888, false)
                    try {
                        for (rotation in listOf(0, 90, 180, 270)) {
                            val results = decoder.read(bitmap, rotation)
                            assertEquals(payload, results.single().rawValue)
                            assertEquals(256, results.single().format)
                            assertTrue(bitmap.sameAs(before))
                        }
                    } finally {
                        before.recycle()
                    }
                }
                decoder.close()
            }
        } finally {
            normal.recycle()
            inverse.recycle()
        }
    }

    @Test
    fun fixtureReproducesDisabledInversionFailure() {
        val normal = fixture()
        val inverse = inverted(normal)
        try {
            val options = buildBarcodeScannerOptions(listOf(256)).apply { tryInvert = false }
            val decoder = ZxingBarcodeDecoder(options)
            assertEquals(payload, decoder.read(normal).single().rawValue)
            assertTrue(decoder.read(inverse).isEmpty())
            decoder.close()
        } finally {
            normal.recycle()
            inverse.recycle()
        }
    }

    @Test
    fun blankFramesDoNotProduceBarcodes() {
        val bitmap = Bitmap.createBitmap(640, 480, Bitmap.Config.ARGB_8888)
        try {
            val decoder = ZxingBarcodeDecoder(buildBarcodeScannerOptions(listOf(256)))
            for (color in listOf(Color.WHITE, Color.BLACK, Color.GRAY)) {
                bitmap.eraseColor(color)
                assertTrue(decoder.read(bitmap).isEmpty())
            }
            decoder.close()
        } finally {
            bitmap.recycle()
        }
    }
}
