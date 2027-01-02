package io.lab517.noo

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

// FlutterFragmentActivity (not FlutterActivity) because local_auth hosts its
// androidx.biometric prompt in a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    private var shareChannel: MethodChannel? = null

    /// The share that started or reached this activity and that Dart has not
    /// collected yet. Dart asks for it once a database is open — a share can
    /// arrive while the password prompt is up — so it waits here, not in a
    /// message nobody is listening for.
    private var pendingShare: Map<String, Any?>? = null

    /// URIs Dart may read back: those of the shares received in this
    /// activity's lifetime. readItem refuses anything else, so the channel
    /// cannot be used to read arbitrary content URIs.
    private val receivedUris = mutableSetOf<String>()

    /// Attachments can be large; reading one must not stall the UI thread.
    private val reader = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A restored activity (process death, then back from recents) is
        // handed its original intent again: the share was already dealt with.
        val flags = intent?.flags ?: 0
        val fromHistory = (flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (savedInstanceState == null && !fromHistory) takeShare(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (takeShare(intent)) shareChannel?.invokeMethod("shareReceived", null)
    }

    override fun onDestroy() {
        reader.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "io.lab517.noo/secure_window"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    if (call.arguments == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        shareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "io.lab517.noo/share"
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePendingShare" -> {
                        val share = pendingShare
                        pendingShare = null
                        result.success(share)
                    }
                    "readItem" -> readItem(call.arguments as? String, result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    /// Record [intent] as the pending share if it is one. Returns whether it
    /// was.
    private fun takeShare(intent: Intent?): Boolean {
        if (intent == null) return false
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) {
            return false
        }

        val uris = mutableListOf<Uri>()
        if (action == Intent.ACTION_SEND) {
            streamExtra(intent)?.let { uris.add(it) }
        } else {
            uris.addAll(streamListExtra(intent))
        }

        val items = uris.filter(::isReadable).map { uri ->
            receivedUris.add(uri.toString())
            describe(uri, intent.type)
        }
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
        // Consumed: a later recreation of the activity must not offer it again.
        setIntent(Intent(Intent.ACTION_MAIN))

        if (items.isEmpty() && text.isNullOrBlank()) return false
        pendingShare = mapOf(
            "text" to text,
            "subject" to subject,
            "items" to items,
        )
        return true
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(intent: Intent): Uri? =
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    @Suppress("DEPRECATION")
    private fun streamListExtra(intent: Intent): List<Uri> =
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
        } ?: emptyList()

    /// Only content URIs from other apps. A file:// URI, or one served by
    /// this app's own providers, would let whoever sends the intent have the
    /// app copy its own private files — the database among them — into a
    /// note, and from there out through sync or a share.
    private fun isReadable(uri: Uri): Boolean {
        if (uri.scheme != "content") return false
        val authority = uri.authority ?: return false
        return !authority.startsWith(packageName)
    }

    private fun describe(uri: Uri, intentType: String?): Map<String, Any?> {
        var name: String? = null
        var size: Long? = null
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                        name = cursor.getString(nameIndex)
                    }
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                        size = cursor.getLong(sizeIndex)
                    }
                }
            }
        } catch (_: Exception) {
            // A provider that will not describe the item still lets it be read.
        }
        val mime = try {
            contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        } ?: intentType
        return mapOf(
            "uri" to uri.toString(),
            "name" to (name ?: uri.lastPathSegment),
            "mimeType" to mime,
            "size" to size,
        )
    }

    private fun readItem(uriString: String?, result: MethodChannel.Result) {
        if (uriString == null || !receivedUris.contains(uriString)) {
            result.error("not_shared", "Not a shared item", null)
            return
        }
        reader.execute {
            try {
                val bytes = contentResolver.openInputStream(Uri.parse(uriString))
                    ?.use { it.readBytes() }
                runOnUiThread {
                    if (bytes == null) {
                        result.error("unreadable", "The item could not be opened", null)
                    } else {
                        result.success(bytes)
                    }
                }
            } catch (e: Throwable) {
                // Throwable, for OutOfMemoryError too: Dart checks the size
                // first, but a provider may not report one.
                runOnUiThread { result.error("unreadable", e.toString(), null) }
            }
        }
    }
}
