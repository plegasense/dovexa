package app.datum.datum

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// FileProvider propio para que no choque con el de ningún plugin.
class SalidaProvider : FileProvider()

/// Recibe archivos desde "Abrir con" / "Compartir" y los copia a la caché para que Dart los abra por ruta.
/// También pinta y entrega lo que se comparte desde la app.
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: String? = null
    private var asked = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dovexa/intent")
        channel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "initial" -> {
                    val p = pending
                    pending = null
                    asked = true
                    result.success(p)
                }
                "render" -> render(call.arguments as Map<*, *>, result)
                "share" -> try {
                    share(call.argument("name")!!, call.argument("mime")!!, call.argument("bytes")!!)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("share", e.message, null)
                }
                else -> result.notImplemented()
            }
        }
        handle(intent, initial = true)
    }

    private fun render(args: Map<*, *>, result: MethodChannel.Result) {
        Thread {
            val made = runCatching { PlanExport.render(args, assets) }
            Handler(Looper.getMainLooper()).post {
                made.fold({ result.success(it) }, { result.error("render", it.toString(), null) })
            }
        }.start()
    }

    /// La salida va aparte de lo recibido: `compartido` se borra con cada archivo que llega.
    private fun share(name: String, mime: String, bytes: ByteArray) {
        val dir = File(cacheDir, "salida")
        dir.deleteRecursively()
        dir.mkdirs()
        val file = File(dir, name)
        file.writeBytes(bytes)
        val uri = FileProvider.getUriForFile(this, "$packageName.salida", file)
        val send = Intent(Intent.ACTION_SEND)
            .setType(mime)
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        send.clipData = ClipData.newRawUri(name, uri)
        startActivity(Intent.createChooser(send, null))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent, initial = false)
    }

    private fun handle(i: Intent?, initial: Boolean) {
        val uri: Uri? = when (i?.action) {
            Intent.ACTION_VIEW -> i.data
            Intent.ACTION_SEND -> @Suppress("DEPRECATION") i.getParcelableExtra(Intent.EXTRA_STREAM)
            else -> null
        }
        if (uri == null) return
        i?.action = null
        Thread {
            val path = copyToCache(uri)
            Handler(Looper.getMainLooper()).post {
                if (path == null) return@post
                // Si Dart ya preguntó mientras se copiaba (archivo grande), se le envía.
                if (initial && !asked) pending = path else channel?.invokeMethod("open", path)
            }
        }.start()
    }

    private fun copyToCache(uri: Uri): String? = try {
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "archivo"
        contentResolver.query(uri, null, null, null, null)?.use { c ->
            val k = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (k >= 0 && c.moveToFirst()) c.getString(k)?.let { name = it }
        }
        name = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val dir = File(cacheDir, "compartido")
        dir.deleteRecursively()
        dir.mkdirs()
        val out = File(dir, name)
        contentResolver.openInputStream(uri)?.use { inp -> out.outputStream().use { inp.copyTo(it) } }
        out.path
    } catch (e: Exception) {
        null
    }
}
