package io.ente.keychain

import android.content.Context
import android.os.UserManager
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.StandardCopyOption
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private val servicePattern = Regex("[a-zA-Z0-9][a-zA-Z0-9._-]*")
private val keyPattern = Regex("[a-zA-Z0-9_-]+")

public class DamagedItemException : GeneralSecurityException()

public class KeychainItem(context: Context, service: String, key: String) {
    init {
        require(!context.isDeviceProtectedStorage)
        require(service.matches(servicePattern))
        require(key.matches(keyPattern))
    }

    private val user = context.getSystemService(UserManager::class.java)
    private val associatedData = key.toByteArray()
    private val alias = "$service.$key"
    private val directory = context.noBackupFilesDir.toPath().resolve(service)
    private val file = directory.resolve(key)
    private val temporary = directory.resolve("$key.new")

    public fun read(): ByteArray? {
        check(user.isUserUnlocked)
        val bytes =
            try {
                Files.readAllBytes(file)
            } catch (_: NoSuchFileException) {
                return null
            }
        if (bytes.size < 28) throw DamagedItemException()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(create = false), GCMParameterSpec(128, bytes, 0, 12))
        cipher.updateAAD(associatedData)
        return try {
            cipher.doFinal(bytes, 12, bytes.size - 12)
        } catch (_: AEADBadTagException) {
            throw DamagedItemException()
        }
    }

    public fun write(data: ByteArray) {
        check(user.isUserUnlocked)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
        cipher.updateAAD(associatedData)
        replace(cipher.iv + cipher.doFinal(data))
    }

    public fun remove() {
        check(user.isUserUnlocked)
        Files.deleteIfExists(temporary)
        Files.deleteIfExists(file)
        keyStore().deleteEntry(alias)
    }

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun key(create: Boolean): SecretKey {
        if (!create || !Files.notExists(file)) {
            return keyStore().getKey(alias, null) as? SecretKey ?: throw DamagedItemException()
        }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply {
                init(
                    KeyGenParameterSpec.Builder(
                            alias,
                            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                        )
                        .setKeySize(256)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .build()
                )
            }
            .generateKey()
    }

    private fun replace(bytes: ByteArray) {
        Files.createDirectories(directory)
        try {
            FileOutputStream(temporary.toFile()).use {
                it.write(bytes)
                it.fd.sync()
            }
            Files.move(
                temporary,
                file,
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } finally {
            Files.deleteIfExists(temporary)
        }
    }
}
