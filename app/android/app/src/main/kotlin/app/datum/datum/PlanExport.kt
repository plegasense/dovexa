package app.datum.datum

import android.content.res.AssetManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Region
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import io.flutter.FlutterInjector
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/// Pinta en un PNG o en una hoja A4 (PDF vectorial) lo que prepara `plan_export.dart`.
object PlanExport {
    private const val IMAGE_SIDE = 3000f
    private const val PREVIEW_SIDE = 2400f
    private val background = Color.rgb(10, 18, 20)

    /// Letras propias de la app ya cargadas, por su ruta en los recursos de Flutter.
    private val faces = ConcurrentHashMap<String, Typeface>()

    private fun face(assets: AssetManager, asset: String) = faces.getOrPut(asset) {
        Typeface.createFromAsset(assets, FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset))
    }

    /// La primera hoja de un PDF como PNG, para verlo antes de entregarlo.
    fun preview(pdf: ByteArray, dir: File): ByteArray {
        val file = File.createTempFile("vista", ".pdf", dir)
        try {
            file.writeBytes(pdf)
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                PdfRenderer(fd).use { doc ->
                    doc.openPage(0).use { page ->
                        val s = PREVIEW_SIDE / max(page.width, page.height)
                        val bitmap = Bitmap.createBitmap(
                            (page.width * s).roundToInt(), (page.height * s).roundToInt(), Bitmap.Config.ARGB_8888,
                        )
                        bitmap.eraseColor(Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        val out = ByteArrayOutputStream()
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                        bitmap.recycle()
                        return out.toByteArray()
                    }
                }
            }
        } finally {
            file.delete()
        }
    }

    fun render(args: Map<*, *>, assets: AssetManager): ByteArray {
        val w = args.f("width")
        val h = args.f("height")
        val left = args.f("left")
        val top = args.f("top")
        val ops = args["ops"] as List<*>
        val out = ByteArrayOutputStream()
        if (args["pdf"] == true) {
            // Hoja a escala: la medida de la página y cuántos puntos del papel es un punto de pantalla.
            val sheet = args["sheet"] as Map<*, *>?
            val pw = sheet?.f("pw")?.roundToInt() ?: if (w >= h) 842 else 595
            val ph = sheet?.f("ph")?.roundToInt() ?: if (w >= h) 595 else 842
            val s = sheet?.f("k") ?: min((pw - 40) / w, (ph - 40) / h)
            val doc = PdfDocument()
            try {
                val page = doc.startPage(PdfDocument.PageInfo.Builder(pw, ph, 1).create())
                val c = page.canvas
                if (sheet != null) {
                    val frame = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        style = Paint.Style.STROKE
                        strokeWidth = 1.4f
                        color = Color.BLACK
                    }
                    (sheet["frame"] as List<*>?)?.let { f ->
                        val r = f.map { (it as Number).toFloat() }
                        c.drawRect(r[0], r[1], r[2], r[3], frame)
                    }
                    (sheet["tag"] as String?)?.let { t ->
                        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = maxOf(11f, pw / 140f); color = Color.BLACK; textAlign = Paint.Align.RIGHT }
                        c.drawText(t, sheet.f("tagX"), sheet.f("tagY"), p)
                    }
                    c.translate(sheet.f("ox"), sheet.f("oy"))
                } else {
                    c.translate((pw - w * s) / 2, (ph - h * s) / 2)
                }
                c.scale(s, s)
                c.clipRect(0f, 0f, w, h)
                c.translate(-left, -top)
                // Cuantos más trazos, más finos: en un plano cargado, más grueso tapa los rótulos.
                val segments = ops.sumOf { ((it as Map<*, *>)["p"] as? FloatArray)?.size?.div(4) ?: 0 }
                val points = if (segments < 4000) 0.6f else if (segments < 30000) 0.4f else 0.25f
                draw(c, ops, points / s, assets)
                doc.finishPage(page)
                doc.writeTo(out)
            } finally {
                doc.close()
            }
        } else {
            val s = IMAGE_SIDE / max(w, h)
            val bitmap = Bitmap.createBitmap((w * s).roundToInt(), (h * s).roundToInt(), Bitmap.Config.ARGB_8888)
            val c = Canvas(bitmap)
            c.drawColor(background)
            c.scale(s, s)
            c.translate(-left, -top)
            draw(c, ops, 1.5f / s, assets)
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            bitmap.recycle()
        }
        return out.toByteArray()
    }

    private fun Map<*, *>.f(key: String) = (this[key] as Number).toFloat()
    private fun Map<*, *>.color(key: String) = (this[key] as Number).toLong().toInt()

    private fun polygon(p: FloatArray) = Path().apply {
        moveTo(p[0], p[1])
        for (i in 2 until p.size - 1 step 2) lineTo(p[i], p[i + 1])
        close()
    }

    private fun draw(c: Canvas, ops: List<*>, hairline: Float, assets: AssetManager) {
        val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
        }
        val area = Paint(Paint.ANTI_ALIAS_FLAG)
        for (any in ops) {
            val op = any as Map<*, *>
            when (op["t"]) {
                "area" -> {
                    // Relleno del plano: lo que queda dentro de un número impar de contornos.
                    val path = Path()
                    for (loop in op["loops"] as List<*>) path.addPath(polygon(loop as FloatArray))
                    path.fillType = Path.FillType.EVEN_ODD
                    area.color = op.color("c")
                    c.save()
                    (op["clip"] as FloatArray?)?.let { c.clipPath(polygon(it)) }
                    c.drawPath(path, area)
                    c.restore()
                }
                "point" -> {
                    area.color = op.color("c")
                    c.drawCircle(op.f("x"), op.f("y"), 1.4f, area)
                }
                "lines" -> {
                    line.color = op.color("c")
                    line.strokeWidth = when {
                        op["w"] != null -> op.f("w")
                        op["k"] != null -> hairline * op.f("k")
                        else -> hairline
                    }
                    c.drawLines(op["p"] as FloatArray, line)
                }
                "fill" -> {
                    area.color = op.color("c")
                    c.drawPath(polygon(op["p"] as FloatArray), area)
                }
                "dot" -> {
                    line.color = op.color("c")
                    line.strokeWidth = 2.5f
                    c.drawCircle(op.f("x"), op.f("y"), 5f, line)
                }
                "text" -> text(c, op, assets)
                // Lo que se dibuje hasta cerrarlo no pinta dentro (máscaras del plano).
                "hole" -> {
                    c.save()
                    val path = polygon(op["p"] as FloatArray)
                    if (Build.VERSION.SDK_INT >= 26) {
                        c.clipOutPath(path)
                    } else {
                        @Suppress("DEPRECATION")
                        c.clipPath(path, Region.Op.DIFFERENCE)
                    }
                }
                "unhole" -> c.restore()
                "label" -> label(c, op)
            }
        }
    }

    /// El mismo anclaje que en pantalla. Se compone a cuerpo 100 y se escala.
    private fun text(c: Canvas, op: Map<*, *>, assets: AssetManager) {
        val s = op["s"] as String
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.LINEAR_TEXT_FLAG or Paint.SUBPIXEL_TEXT_FLAG)
        paint.textSize = 100f
        (op["font"] as String?)?.let { paint.typeface = face(assets, it) }
        paint.color = op.color("c")
        val unit = op.f("h") / 100f
        val k = op.f("k")
        val ax = (op["ax"] as Number).toInt()
        var width = ceil(Layout.getDesiredWidth(s, paint)).toInt()
        val wrap = op.f("wrap")
        if (wrap > 0) {
            // Una palabra más ancha que la caja sobresale; no se parte.
            val word = s.split(' ', '\n').maxOf { ceil(Layout.getDesiredWidth(it, paint)).toInt() }
            width = min(width, max(word, (wrap / k / unit).roundToInt()))
        }
        val layout = StaticLayout.Builder.obtain(s, 0, s.length, paint, max(1, width))
            .setAlignment(
                when (ax) {
                    1 -> Layout.Alignment.ALIGN_CENTER
                    2 -> Layout.Alignment.ALIGN_OPPOSITE
                    else -> Layout.Alignment.ALIGN_NORMAL
                },
            )
            .setIncludePad(false)
            .build()
        val base = layout.getLineBaseline(0).toFloat()
        val cap = 100f * op.f("cap")
        val dy = when (op["ay"]) {
            "bottom" -> -layout.height.toFloat()
            "middle" -> if (op["multi"] == true) -layout.height / 2f else cap / 2 - base
            "top" -> cap - base
            else -> -base
        }
        c.save()
        (op["clip"] as FloatArray?)?.let { c.clipPath(polygon(it)) }
        c.translate(op.f("x"), op.f("y"))
        c.rotate(op.f("a"))
        c.scale(k * unit, unit)
        c.translate(-layout.width * ax / 2f, dy)
        layout.draw(c)
        c.restore()
    }

    private fun label(c: Canvas, op: Map<*, *>) {
        val s = op["s"] as String
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = 13f
            isFakeBoldText = true
        }
        val width = paint.measureText(s) + 14
        val x = if (op["left"] == true) op.f("x") else op.f("x") - width / 2
        val y = op.f("y")
        val base = y - (paint.ascent() + paint.descent()) / 2
        paint.color = op.color("bg")
        if (op["halo"] == true) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 3.5f
            paint.strokeJoin = Paint.Join.ROUND
            c.drawText(s, x + 7, base, paint)
            paint.style = Paint.Style.FILL
        } else {
            c.drawRoundRect(RectF(x, y - 11, x + width, y + 11), 8f, 8f, paint)
        }
        paint.color = op.color("c")
        c.drawText(s, x + 7, base, paint)
    }
}
