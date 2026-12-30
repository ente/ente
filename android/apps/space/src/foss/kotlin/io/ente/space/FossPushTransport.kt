package io.ente.space

import android.content.Context

internal fun createPushTransport(context: Context): PushTransport {
    context.applicationContext
    return FossPushTransport
}

private object FossPushTransport : PushTransport {
    override val supported: Boolean = false

    override suspend fun token(): String? = null

    override suspend fun deleteToken(): Boolean = true

    override fun setAutoInitEnabled(enabled: Boolean) = Unit
}
