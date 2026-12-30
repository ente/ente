package io.ente.space

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine

internal fun createPushTransport(context: Context): PushTransport =
    PlayPushTransport(context.applicationContext)

private class PlayPushTransport(private val context: Context) : PushTransport {
    override val supported: Boolean = true

    override suspend fun token(): String? {
        val messaging = messaging(autoInit = true)
        return suspendCancellableCoroutine { continuation ->
            messaging.token.addOnCompleteListener { task ->
                if (!continuation.isActive) return@addOnCompleteListener
                continuation.resume(if (task.isSuccessful) task.result else null)
            }
        }
    }

    override suspend fun deleteToken(): Boolean {
        val messaging = messaging(autoInit = false)
        return suspendCancellableCoroutine { continuation ->
            messaging.deleteToken().addOnCompleteListener { task ->
                if (!continuation.isActive) return@addOnCompleteListener
                continuation.resume(task.isSuccessful)
            }
        }
    }

    override fun setAutoInitEnabled(enabled: Boolean) {
        if (!enabled && FirebaseApp.getApps(context).isEmpty()) return
        messaging(autoInit = enabled)
    }

    private fun messaging(autoInit: Boolean): FirebaseMessaging {
        synchronized(this) {
            if (FirebaseApp.getApps(context).isEmpty()) {
                val options =
                    FirebaseOptions.Builder()
                        .setApplicationId(FirebaseApplicationId)
                        .setApiKey(FirebaseApiKey)
                        .setProjectId(FirebaseProjectId)
                        .setGcmSenderId(FirebaseSenderId)
                        .setStorageBucket(FirebaseStorageBucket)
                        .build()
                FirebaseApp.initializeApp(context, options)
            }
            return FirebaseMessaging.getInstance().apply { isAutoInitEnabled = autoInit }
        }
    }
}

private const val FirebaseApplicationId = "1:817308839677:android:49e3e45338e140f5185894"
private const val FirebaseApiKey = "AIzaSyDoyvjcoP88P956UKJCepTbhqZAoks6ntM"
private const val FirebaseProjectId = "ente-photos-d38a3"
private const val FirebaseSenderId = "817308839677"
private const val FirebaseStorageBucket = "ente-photos-d38a3.firebasestorage.app"
