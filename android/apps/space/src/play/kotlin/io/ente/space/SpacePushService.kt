package io.ente.space

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class SpacePushService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        (application as SpaceApp).push.onNewToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val ciphertext = message.data[PushCiphertextField]?.takeIf(String::isNotBlank) ?: return
        (application as SpaceApp).push.onIncomingCiphertext(ciphertext)
    }
}
