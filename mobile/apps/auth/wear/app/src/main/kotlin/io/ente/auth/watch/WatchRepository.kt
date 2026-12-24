package io.ente.auth.watch

import android.content.Context
import io.ente.auth.watch.bindings.WatchRead
import io.ente.auth.watch.bindings.generateKey
import io.ente.auth.watch.bindings.readWatch
import java.io.File

internal class WatchRepository(context: Context) {
    private val keys = ProtectedKeyStore(context)
    private val envelope = DeviceFile(File(context.noBackupFilesDir, "watch/snapshot"))

    fun read(items: List<DataLayer.Item>): WatchRead = synchronized(lock) {
        val key = keys.read()
        try {
            val incoming = items.filter { it.path.startsWith(DataLayer.snapshot("")) }.map { it.data }
            readWatch(key, envelope.read(), incoming).also { read ->
                read.store?.let(envelope::write)
                if (read.removeEnvelope) envelope.remove()
                if (read.removeKey) keys.remove()
            }
        } finally {
            key?.fill(0)
        }
    }

    fun enroll() {
        synchronized(lock) {
            if (keys.exists) return
            val key = generateKey()
            try {
                envelope.remove()
                keys.write(key)
            } finally {
                key.fill(0)
            }
        }
    }

    fun erase() = synchronized(lock) {
        keys.remove()
        envelope.remove()
    }

    private companion object {
        val lock = Any()
    }
}
