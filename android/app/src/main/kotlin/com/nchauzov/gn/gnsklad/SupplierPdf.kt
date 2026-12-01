package com.nchauzov.gn.gnsklad

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.roundToInt

internal fun renderSupplierPdfPage(filesDir: File, path: String, index: Int): Map<String, Any> {
    val file = File(path).canonicalFile
    require(file.parentFile == File(filesDir, "supplier-pdf-view").canonicalFile && file.isFile)

    val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    val renderer = try {
        PdfRenderer(descriptor) // Takes ownership of the descriptor on success.
    } catch (e: Exception) {
        descriptor.close()
        throw e
    }
    renderer.use { pdf ->
        require(index in 0 until pdf.pageCount)
        pdf.openPage(index).use { page ->
            // Bound bitmap memory on handheld terminals, regardless of the PDF page size.
            val scale = 2000.0 / maxOf(page.width, page.height)
            val width = (page.width * scale).roundToInt().coerceAtLeast(1)
            val height = (page.height * scale).roundToInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            try {
                bitmap.eraseColor(Color.WHITE)
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                val output = ByteArrayOutputStream()
                check(bitmap.compress(Bitmap.CompressFormat.JPEG, 92, output))
                return mapOf("count" to pdf.pageCount, "image" to output.toByteArray())
            } finally {
                bitmap.recycle()
            }
        }
    }
}
