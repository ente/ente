package io.ente.auth.watch

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.security.keystore.UserNotAuthenticatedException
import io.ente.auth.watch.bindings.Codes
import io.ente.auth.watch.bindings.Entry
import io.ente.auth.watch.bindings.WatchRead
import io.ente.auth.watch.bindings.storageFailedStatus
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class WatchCompanion(context: Context) {
    enum class Message { connectPhone, hidden, setup, approvePhone, noAccounts, offline, unlockWatch,
        storageFailed, secureStorageUnavailable, setupFailed, syncFailed, ready }
    data class State(val entries: List<Entry> = emptyList(), val codes: Codes? = null,
                     val message: Message = Message.hidden, val canEnroll: Boolean = false,
                     val canErase: Boolean = false)
    private val appContext = context.applicationContext
    private val repository = WatchRepository(appContext)
    private val transport = DataLayer(appContext)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var visible = false
    private var setUpBefore = false
    var onChange: ((State) -> Unit)? = null

    fun setVisible(value: Boolean) {
        visible = value
        if (!value) onChange?.invoke(State(message = Message.hidden))
        enqueue { if (value) refresh() else transport.stop() }
    }

    fun enroll() = action { repository.enroll() }

    fun erase() = action { repository.erase() }

    fun retry() { enqueue { if (visible) refresh() } }

    private fun action(block: () -> Unit) {
        enqueue {
            if (!visible) return@enqueue
            try { block(); refresh() } catch (error: Exception) { failed(error, storageFailure = false) }
        }
    }

    private fun refresh() {
        if (!visible) return
        val saved = try {
            repository.read(emptyList())
        } catch (error: Exception) { failed(error, storageFailure = true); return }
        if (saved.codes.entries().isNotEmpty()) emit(state(saved, emptyList(), emptySet()))
        else saved.codes.close()
        val (items, nodes) = try {
            transport.start { enqueue { if (visible) refresh() } }
            transport.items() to transport.connectedNodes()
        } catch (_: Exception) { emptyList<DataLayer.Item>() to emptySet<String>() }
        val local = try {
            repository.read(items)
        } catch (error: Exception) { failed(error, storageFailure = true); return }
        publish(local.status)
        val next = state(local, items, nodes)
        setUpBefore = setUpBefore || local.enrolled || local.hasEnvelope
        if (next.canEnroll && !setUpBefore) {
            setUpBefore = true
            next.codes?.close()
            enroll()
        } else emit(next)
    }

    private fun state(local: WatchRead, items: List<DataLayer.Item>, nodes: Set<String>): State {
        val entries = local.codes.entries()
        val enrolled = local.enrolled
        val phones = items.filter { it.path == DataLayer.PHONE && it.node in nodes }
        val canEnroll = !enrolled && phones.isNotEmpty()
        val message = when {
            local.invalidIncoming -> Message.syncFailed
            canEnroll -> Message.setup
            !enrolled -> Message.connectPhone
            !local.hasEnvelope -> Message.approvePhone
            phones.isEmpty() -> Message.offline
            entries.isEmpty() -> Message.noAccounts
            else -> Message.ready
        }
        return State(entries, local.codes, message, canEnroll, enrolled || local.hasEnvelope)
    }

    private fun failed(error: Exception, storageFailure: Boolean) {
        val locked = isLocked(error)
        if (storageFailure && !locked) publish(storageFailedStatus())
        val message = when {
            locked -> Message.unlockWatch
            error is ProtectedKeyStore.Insecure -> Message.secureStorageUnavailable
            storageFailure -> Message.storageFailed
            else -> Message.setupFailed
        }
        emit(State(message = message, canErase = true))
    }

    private fun publish(status: ByteArray) {
        try {
            transport.start { enqueue { if (visible) refresh() } }
            transport.put(DataLayer.WATCH, status)
        } catch (_: Exception) { }
    }

    private fun enqueue(operation: () -> Unit) {
        try { worker.execute(operation) } catch (_: RejectedExecutionException) {
        }
    }

    private fun emit(state: State) {
        main.post {
            val handler = onChange
            if (visible && handler != null) handler(state)
            else state.codes?.close()
        }
    }

    fun close() {
        visible = false
        onChange = null
        worker.execute { transport.stop() }
        worker.shutdown()
    }

    companion object {
        const val PREFERENCES = "watch"
        const val SELECTED_TAG_KEY = "selectedTag"

        private fun isLocked(error: Throwable) = error is ProtectedKeyStore.Locked ||
            generateSequence(error) { it.cause }.any { it is UserNotAuthenticatedException }

        fun syncInBackground(context: Context) {
            val appContext = context.applicationContext
            val transport = DataLayer(appContext)
            try {
                transport.start()
                val items = transport.items()
                val status = try {
                    val read = WatchRepository(appContext).read(items)
                    read.codes.close()
                    read.status
                } catch (error: Exception) {
                    if (isLocked(error)) return
                    storageFailedStatus()
                }
                transport.put(DataLayer.WATCH, status)
            } catch (_: Exception) {
            } finally {
                transport.stop()
            }
        }
    }
}
