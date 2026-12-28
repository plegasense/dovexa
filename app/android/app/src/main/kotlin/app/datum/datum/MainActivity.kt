package app.datum.datum

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.OutputStream
import java.util.concurrent.Executors

/// FileProvider propio para que no choque con el de ningún plugin.
class SalidaProvider : FileProvider()

/// Recibe archivos desde "Abrir con" / "Compartir" y los copia a la caché para que Dart los abra por ruta.
/// También pinta y entrega lo que se comparte desde la app.
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: String? = null
    private var asked = false
    /// Guardado a la espera de que el usuario elija dónde.
    private var saving: Pair<MethodChannel.Result, (OutputStream) -> Unit>? = null
    private var restored = false
    /// El archivo a la vista: si Android cierra la app en segundo plano, al volver se reabre.
    private var current: String? = null
    private val copier = Executors.newSingleThreadExecutor()
    @Volatile private var latest = 0
    @Volatile private var delivered: File? = null
    @Volatile private var deliveredAll: List<File> = emptyList()

    override fun onCreate(savedInstanceState: Bundle?) {
        restored = savedInstanceState != null
        current = savedInstanceState?.getString("abierto")?.takeIf { File(it).exists() }
        pending = current
        delivered = current?.let { File(it) }
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("abierto", current)
    }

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
                "current" -> {
                    current = call.arguments as String?
                    result.success(null)
                }
                "render" -> background("render", result) { PlanExport.render(call.arguments as Map<*, *>, assets) }
                "share" -> try {
                    val file = File(outDir(), call.argument("name")!!)
                    file.writeBytes(call.argument("bytes")!!)
                    share(listOf(file), call.argument("mime")!!)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("share", e.message, null)
                }
                "ramMb" -> {
                    val mi = android.app.ActivityManager.MemoryInfo()
                    (getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager).getMemoryInfo(mi)
                    result.success((mi.totalMem / 1048576).toInt())
                }
                "shareFiles" -> shareFiles((call.arguments as List<*>).map { File(it as String) }, result)
                "save" -> save(call, result)
                "view" -> try {
                    view(Uri.parse(call.argument("uri")), call.argument("mime")!!)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("view", e.message, null)
                }
                "preview" -> background("preview", result) { PlanExport.preview(call.arguments as ByteArray, cacheDir) }
                else -> result.notImplemented()
            }
        }
        // Si Android rehace la pantalla (o se vuelve desde Recientes), el primer archivo ya se trató.
        val old = restored || (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (!old) handle(intent, initial = true)
    }

    private fun background(code: String, result: MethodChannel.Result, work: () -> ByteArray) {
        Thread {
            val made = runCatching(work)
            Handler(Looper.getMainLooper()).post {
                made.fold({ result.success(it) }, { result.error(code, it.toString(), null) })
            }
        }.start()
    }

    /// El archivo abierto, tal cual, con los que se le añadieron. Se copia aparte porque puede ser grande.
    private fun shareFiles(sources: List<File>, result: MethodChannel.Result) {
        copier.execute {
            val made = runCatching {
                val dir = outDir()
                sources.map { it.copyTo(File(dir, it.name), overwrite = true) }
            }
            Handler(Looper.getMainLooper()).post {
                made.mapCatching { share(it, "application/octet-stream") }
                    .fold({ result.success(null) }, { result.error("share", it.message, null) })
            }
        }
    }

    /// La salida va aparte de lo recibido: `compartido` se borra con cada archivo que llega.
    private fun outDir(): File {
        val dir = File(cacheDir, "salida")
        dir.deleteRecursively()
        dir.mkdirs()
        return dir
    }

    private fun share(files: List<File>, mime: String) {
        val uris = ArrayList(files.map { FileProvider.getUriForFile(this, "$packageName.salida", it) })
        val send = Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE)
            .setType(mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        if (uris.size == 1) {
            send.putExtra(Intent.EXTRA_STREAM, uris[0])
        } else {
            send.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        }
        val clip = ClipData.newRawUri(files[0].name, uris[0])
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        send.clipData = clip
        val chooser = Intent.createChooser(send, null)
        // Que Dovexa no se ofrezca a sí misma.
        chooser.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf(componentName))
        startActivity(chooser)
    }

    /// El usuario elige dónde; el contenido viene en memoria (`bytes`) o de un archivo (`path`).
    private fun save(call: MethodCall, result: MethodChannel.Result) {
        if (saving != null) return result.error("save", "busy", null)
        val bytes: ByteArray? = call.argument("bytes")
        val path: String? = call.argument("path")
        saving = result to { out ->
            if (bytes != null) out.write(bytes) else File(path!!).inputStream().use { it.copyTo(out) }
        }
        try {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(call.argument("mime"))
                .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
            startActivityForResult(intent, SAVE)
        } catch (e: Exception) {
            saving = null
            result.error("save", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != SAVE) return super.onActivityResult(requestCode, resultCode, data)
        val (result, write) = saving ?: return
        saving = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) return result.success(null)
        copier.execute {
            val made = runCatching { contentResolver.openOutputStream(uri, "wt")!!.use(write) }
            // A medias no sirve: se quita.
            if (made.isFailure) runCatching { DocumentsContract.deleteDocument(contentResolver, uri) }
            Handler(Looper.getMainLooper()).post {
                made.fold({ result.success(uri.toString()) }, { result.error("save", it.message, null) })
            }
        }
    }

    private fun view(uri: Uri, mime: String) {
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        intent.clipData = ClipData.newRawUri(null, uri)
        // Dovexa no muestra PDF ni imágenes: que no se ofrezca.
        startActivity(Intent.createChooser(intent, null).putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf(componentName)))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent, initial = false)
    }

    private fun handle(i: Intent?, initial: Boolean) {
        val all: List<Uri> = when (i?.action) {
            Intent.ACTION_VIEW -> {
                val clip = i.clipData
                if (clip != null && clip.itemCount > 1) (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
                else listOfNotNull(i.data)
            }
            Intent.ACTION_SEND -> listOfNotNull(@Suppress("DEPRECATION") i.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
            Intent.ACTION_SEND_MULTIPLE ->
                @Suppress("DEPRECATION") (i.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: arrayListOf<Uri>())
            else -> emptyList()
        }
        val total = all.size
        val uris = all.take(MAX_FILES)
        if (uris.isEmpty()) return
        i?.action = null
        pending = null // un archivo nuevo manda sobre el que se iba a reabrir
        val n = ++latest
        // Las copias van de una en una; si llega otro archivo, el anterior ya no se abre.
        copier.execute {
            val files = uris.mapIndexed { k, u -> copyToCache(u, clean = k == 0, k) }
            Handler(Looper.getMainLooper()).post {
                if (n != latest) return@post
                delivered = files[0]
                deliveredAll = files
                // Varias rutas van separadas por salto de línea.
                // Si llegaron más de los que caben, la última línea es «#» y el total.
                val paths = files.joinToString("\n") { it.path } + if (total > files.size) "\n#$total" else ""
                // Si Dart ya preguntó mientras se copiaba (archivo grande), se le envía.
                if (initial && !asked) pending = paths else channel?.invokeMethod("open", paths)
            }
        }
    }

    /// Devuelve siempre una ruta: si no se pudo copiar, no existe y la app avisa al abrirla.
    private fun copyToCache(uri: Uri, clean: Boolean = true, k: Int = 0): File {
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "archivo"
        runCatching {
            contentResolver.query(uri, null, null, null, null)?.use { c ->
                val k = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (k >= 0 && c.moveToFirst()) c.getString(k)?.let { name = it }
            }
        }
        name = name.replace(Regex("[\\\\/:*?\"<>|\\n]"), "_")
        // Otra app no puede pedir con file:// un archivo privado de Dovexa: se trata como ilegible.
        if (uri.scheme == "file") {
            val own = File(applicationInfo.dataDir).canonicalPath + "/"
            val target = runCatching { File(uri.path!!).canonicalPath }.getOrNull()
            if (target == null || target.startsWith(own)) return File(cacheDir, "rechazado/$name")
        }
        val dir = File(cacheDir, "compartido")
        // El archivo abierto no se borra: puede estar leyéndose todavía.
        val keep = (deliveredAll.map { it.parentFile } + delivered?.parentFile).filterNotNull().toSet()
        if (clean) dir.listFiles()?.filter { it !in keep }?.forEach { it.deleteRecursively() }
        val sub = File(dir, "${System.currentTimeMillis()}_$k")
        sub.mkdirs()
        val out = File(sub, name)
        try {
            contentResolver.openInputStream(uri)?.use { inp -> out.outputStream().use { inp.copyTo(it) } }
        } catch (e: Exception) {
            out.delete()
        }
        return out
    }

    private companion object {
        const val SAVE = 4711
        const val MAX_FILES = 3
    }
}
