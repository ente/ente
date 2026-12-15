package io.ente.auth.watch

import android.content.Context
import android.net.Uri
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.CapabilityClient
import com.google.android.gms.wearable.DataClient
import com.google.android.gms.wearable.PutDataRequest
import com.google.android.gms.wearable.Wearable
import java.util.concurrent.TimeUnit

class DataLayer(private val context: Context) {
    class Item(val node: String, val path: String, val data: ByteArray)
    private var client: DataClient? = null
    private var localNode: String? = null
    private var published: MutableMap<String, ByteArray>? = null
    private var detach: (() -> Unit)? = null

    fun start(changed: (() -> Unit)? = null) {
        if (client != null) return
        check(GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) == ConnectionResult.SUCCESS)
        val candidate = Wearable.getDataClient(context)
        GoogleApiAvailability.getInstance().checkApiAvailability(candidate).waitFor()
        val node = Wearable.getNodeClient(context).localNode.waitFor().id
        if (changed != null) {
            val capabilities = Wearable.getCapabilityClient(context)
            val data = DataClient.OnDataChangedListener { events ->
                if (events.any { it.dataItem.uri.host != node && it.dataItem.uri.path?.startsWith(ROOT) == true }) {
                    changed()
                }
            }
            val peers = CapabilityClient.OnCapabilityChangedListener { changed() }
            candidate.addListener(data).waitFor()
            capabilities.addListener(peers, CAPABILITY).waitFor()
            detach = {
                candidate.removeListener(data)
                capabilities.removeListener(peers)
            }
        }
        localNode = node
        client = candidate
    }

    fun stop() {
        detach?.invoke()
        detach = null
        client = null
        published = null
    }

    fun items(): List<Item> {
        val buffer = checkNotNull(client).dataItems.waitFor()
        val items = try {
            buffer.mapNotNull { item ->
                val node = item.uri.host
                val path = item.uri.path
                val data = item.data
                if (node == null || path == null || data == null || !path.startsWith(ROOT)) null
                else Item(node, path, data.copyOf())
            }
        } finally { buffer.release() }
        published = items.filter { it.node == localNode }.associateTo(mutableMapOf()) { it.path to it.data }
        return items.filter { it.node != localNode }
    }

    fun connectedNodes(): Set<String> = Wearable.getNodeClient(context).connectedNodes.waitFor()
        .map { it.id }.toSet()

    fun capableNodes(): Set<String> = Wearable.getCapabilityClient(context)
        .getCapability(CAPABILITY, CapabilityClient.FILTER_REACHABLE).waitFor().nodes.map { it.id }.toSet()

    fun put(path: String, data: ByteArray) {
        if (published?.get(path)?.contentEquals(data) == true) return
        checkNotNull(client).putDataItem(PutDataRequest.create(path).setData(data).setUrgent()).waitFor()
        published?.set(path, data.copyOf())
    }

    fun delete(path: String) {
        if (published?.containsKey(path) == false) return
        val uri = Uri.Builder().scheme("wear").authority(localNode).path(path).build()
        checkNotNull(client).deleteDataItems(uri).waitFor()
        published?.remove(path)
    }

    companion object {
        const val ROOT = "/auth/v2/"
        const val PHONE = ROOT + "phone"
        const val WATCH = ROOT + "watch"
        const val CAPABILITY = "ente_auth_watch_sync"
        fun snapshot(id: String) = ROOT + "snapshot/" + id
    }
}

private fun <T> Task<T>.waitFor(): T = Tasks.await(this, 10, TimeUnit.SECONDS)
