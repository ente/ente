package io.ente.widgets

import android.content.Context
import java.io.DataOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.BufferUnderflowException
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

public sealed interface WidgetSnapshot {
    public data object Missing : WidgetSnapshot

    public data object Expired : WidgetSnapshot

    public class Current
    internal constructor(
        public val content: String,
        public val files: Map<String, File>,
        public val expires: Instant,
    ) : WidgetSnapshot
}

private class Manifest(
    val expires: Instant,
    val content: String,
    val entries: List<Pair<String, String>>,
)

// What an app has approved for the Home Screen, and nothing else: the widget draws from here and
// never opens the app's catalog, credentials or originals. An app writes through one instance, so
// that a revocation always comes after a publication that was under way.
public class WidgetStore internal constructor(private val folder: File) {
    private val manifest = File(folder, "manifest")
    private val changing = Mutex()

    public constructor(
        context: Context,
        name: String,
    ) : this(File(context.noBackupFilesDir, "widgets/$name"))

    public suspend fun publish(content: String, files: Map<String, ByteArray>, expires: Instant) {
        change {
            val fresh = File(folder, UUID.randomUUID().toString())
            try {
                Files.createDirectories(fresh.toPath())
                for ((name, bytes) in files) write(File(fresh, name)) { it.write(bytes) }
                replaceManifest(expires, content, files.keys.map { it to "${fresh.name}/$it" })
            } catch (failure: IOException) {
                // Most likely there is no room, so leave none of it behind.
                fresh.deleteRecursively()
                throw failure
            }
            folder.listFiles { it.isDirectory && it != fresh }?.forEach { it.deleteRecursively() }
        }
    }

    // Keeps what is published for longer, without writing its files again.
    public suspend fun renew(expires: Instant) {
        change { readManifest()?.let { replaceManifest(expires, it.content, it.entries) } }
    }

    public suspend fun revoke() {
        change {
            Files.deleteIfExists(manifest.toPath())
            folder.deleteRecursively()
        }
    }

    public fun read(at: Instant = Instant.now()): WidgetSnapshot {
        val current = readManifest() ?: return WidgetSnapshot.Missing
        if (at >= current.expires) return WidgetSnapshot.Expired
        return WidgetSnapshot.Current(
            current.content,
            current.entries.associate { (name, path) -> name to File(folder, path) },
            current.expires,
        )
    }

    // A damaged file counts as none, so its lengths are checked before anything is made for them.
    private fun readManifest(): Manifest? =
        try {
            val input = ByteBuffer.wrap(manifest.readBytes())
            fun text(): String {
                val length = input.getInt()
                if (length !in 0..input.remaining()) throw BufferUnderflowException()
                return ByteArray(length).also { input.get(it) }.decodeToString()
            }
            val expires = Instant.ofEpochMilli(input.getLong())
            val content = text()
            val count = input.getInt()
            if (count !in 0..input.remaining()) throw BufferUnderflowException()
            val entries = List(count) { text() to text() }
            Manifest(expires, content, entries).takeIf {
                !input.hasRemaining() && entries.all { (_, path) -> File(folder, path).isFile }
            }
        } catch (_: IOException) {
            null
        } catch (_: BufferUnderflowException) {
            null
        }

    private fun replaceManifest(
        expires: Instant,
        content: String,
        entries: List<Pair<String, String>>,
    ) {
        val next = File(folder, "manifest.new")
        writeManifest(next, expires, content, entries)
        Files.move(
            next.toPath(),
            manifest.toPath(),
            StandardCopyOption.ATOMIC_MOVE,
            StandardCopyOption.REPLACE_EXISTING,
        )
    }

    private suspend fun change(work: () -> Unit) {
        changing.withLock { withContext(Dispatchers.IO) { work() } }
    }
}

private fun writeManifest(
    file: File,
    expires: Instant,
    content: String,
    entries: List<Pair<String, String>>,
) {
    write(file) { output ->
        DataOutputStream(output).run {
            writeLong(expires.toEpochMilli())
            writeText(content)
            writeInt(entries.size)
            for ((name, path) in entries) {
                writeText(name)
                writeText(path)
            }
        }
    }
}

private fun write(file: File, content: (OutputStream) -> Unit) {
    FileOutputStream(file).use {
        content(it)
        it.fd.sync()
    }
}

private fun DataOutputStream.writeText(text: String) {
    val bytes = text.toByteArray()
    writeInt(bytes.size)
    write(bytes)
}
