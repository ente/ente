package io.ente.auth.watch

import android.app.KeyguardManager
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

internal class ProtectedKeyStore(context: Context) {
    class Locked : Exception()
    class Insecure : Exception()

    private val keyguard = context.getSystemService(KeyguardManager::class.java)
    private val file = DeviceFile(File(context.noBackupFilesDir, "watch/private-key"))

    val exists: Boolean get() = file.exists

    fun read(): ByteArray? {
        val data = file.read() ?: return null
        if (keyguard.isDeviceLocked) throw Locked()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, keyStore().getKey(ALIAS, null) as SecretKey,
            GCMParameterSpec(TAG_BITS, data, 0, IV_BYTES))
        cipher.updateAAD(ASSOCIATED_DATA)
        return cipher.doFinal(data, IV_BYTES, data.size - IV_BYTES)
    }

    fun write(secret: ByteArray) {
        if (!keyguard.isDeviceSecure || keyguard.isDeviceLocked) throw Locked()
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER)
        generator.init(KeyGenParameterSpec.Builder(ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setUserAuthenticationRequired(true)
            .setUserAuthenticationParameters(36 * 60 * 60, KeyProperties.AUTH_DEVICE_CREDENTIAL)
            .setUnlockedDeviceRequired(true).build())
        val key = generator.generateKey()
        try {
            val info = SecretKeyFactory.getInstance(key.algorithm, PROVIDER)
                .getKeySpec(key, KeyInfo::class.java) as KeyInfo
            @Suppress("DEPRECATION")
            if (!info.isInsideSecureHardware) throw Insecure()
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key)
            cipher.updateAAD(ASSOCIATED_DATA)
            file.write(cipher.iv + cipher.doFinal(secret))
        } catch (error: Exception) {
            keyStore().deleteEntry(ALIAS)
            throw error
        }
    }

    fun remove() {
        file.remove()
        keyStore().deleteEntry(ALIAS)
    }

    private fun keyStore() = KeyStore.getInstance(PROVIDER).apply { load(null) }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "io.ente.auth.watch.enrollment"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
        const val TAG_BITS = 128
        val ASSOCIATED_DATA = "io.ente.auth.watch.private-key/v1".toByteArray()
    }
}
