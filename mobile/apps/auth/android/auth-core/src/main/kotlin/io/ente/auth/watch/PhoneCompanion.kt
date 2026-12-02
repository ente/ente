package io.ente.auth.watch

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class PhoneCompanion(context: Context) {
    class Status(val connected: Boolean, val data: ByteArray)
    class State(val available: Boolean, val vaultEpoch: String, val record: ByteArray?, val statuses: List<Status>)
    private val directory = File(context.noBackupFilesDir, "watch")
    private val epoch = VaultEpoch(File(directory, "epoch"))
    private val record = DeviceFile(File(directory, "phone-state"))
    private val transport = DataLayer(context.applicationContext)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var foreground = false
    var onChange: (() -> Unit)? = null

    fun setForeground(value: Boolean) {
        foreground = value
        if (!value) enqueue { transport.stop() }
    }

    fun state(completion: (Result<State>) -> Unit) = execute(completion) {
        val statuses = if (foreground) try { statuses() } catch (_: Exception) { null } else null
        State(statuses != null, epoch.current(), record.read(), statuses.orEmpty())
    }

    fun store(record: ByteArray?, envelope: ByteArray?, enrollmentID: String?,
              completion: (Result<Unit>) -> Unit) = execute(completion) {
        when {
            record == null -> this.record.remove()
            !(this.record.read() contentEquals record) -> this.record.write(record)
        }
        if (enrollmentID != null) {
            val path = DataLayer.snapshot(enrollmentID)
            try {
                transport.start { main.post { onChange?.invoke() } }
                if (envelope == null) transport.delete(path) else transport.put(path, envelope)
            } finally {
                if (!foreground) transport.stop()
            }
        }
    }

    fun clear(completion: (Result<Unit>) -> Unit) = execute<Unit>(completion) { epoch.advance() }

    private fun statuses(): List<Status> {
        transport.start { main.post { onChange?.invoke() } }
        val items = transport.items()
        transport.put(DataLayer.PHONE, PRESENCE)
        val nodes = transport.connectedNodes()
        return items.filter { it.path == DataLayer.WATCH }.map { Status(it.node in nodes, it.data) }
    }

    private fun <T> execute(completion: (Result<T>) -> Unit, operation: () -> T) = enqueue {
        val result = try { Result.success(operation()) } catch (error: Exception) { Result.failure(error) }
        main.post { completion(result) }
    }

    private fun enqueue(operation: () -> Unit) {
        try { worker.execute(operation) } catch (_: RejectedExecutionException) {
        }
    }

    fun close() {
        foreground = false
        onChange = null
        worker.execute { transport.stop() }
        worker.shutdown()
    }

    private companion object {
        val PRESENCE = "{}".toByteArray()
    }
}
