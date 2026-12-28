package io.ente.accounts

import android.content.Context
import android.os.UserManager
import io.ente.accounts.bindings.AccountReader
import io.ente.accounts.bindings.AccountSnapshot
import io.ente.accounts.bindings.AccountStorage
import io.ente.accounts.bindings.DeviceSession
import io.ente.accounts.bindings.RustAuthentication
import io.ente.accounts.bindings.RustLoginStore
import io.ente.accounts.bindings.StorageException
import io.ente.accounts.bindings.defaultApiOrigin
import io.ente.keychain.DamagedItemException
import io.ente.keychain.KeychainItem
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.withContext

public class LoginStore(
    context: Context,
    packageName: String,
    version: String,
    passkeyRedirect: String,
) {
    public companion object {
        public val defaultServer: String
            get() = defaultApiOrigin()
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val accounts =
        RustLoginStore(
            packageName,
            version,
            passkeyRedirect,
            DeviceStorage(context.applicationContext, packageName),
        )

    public val rustStore: RustLoginStore
        get() = accounts

    public fun authFlow(): RustAuthentication = accounts.authFlow()

    public suspend fun snapshot(): AccountSnapshot =
        withContext(Dispatchers.IO) { accounts.snapshot() }

    public suspend fun select(id: String): Unit =
        withContext(Dispatchers.IO) { accounts.select(id) }

    public suspend fun devices(id: String): List<DeviceSession> = accounts.devices(id)

    public suspend fun recoveryWords(id: String): String =
        withContext(Dispatchers.IO) { accounts.recoveryWords(id) }

    public suspend fun logout(id: String): Deferred<Unit>? =
        withContext(Dispatchers.IO) {
            val revocation = accounts.logout(id) ?: return@withContext null
            scope.async { revocation.use { it.revoke() } }
        }
}

public fun accountReader(context: Context, packageName: String, version: String): AccountReader =
    AccountReader(packageName, version, DeviceStorage(context.applicationContext, packageName))

private class DeviceStorage(private val context: Context, packageName: String) : AccountStorage {
    init {
        require(!context.isDeviceProtectedStorage)
    }

    private val user = context.getSystemService(UserManager::class.java)
    private val key by lazy { KeychainItem(context, "$packageName.account", "installation") }
    private val vault by lazy { context.noBackupFilesDir.toPath().resolve("global/accounts.vault") }

    override fun readVault(): ByteArray? = access {
        try {
            Files.readAllBytes(vault)
        } catch (_: NoSuchFileException) {
            null
        }
    }

    override fun writeVault(bytes: ByteArray) {
        access {
            Files.createDirectories(vault.parent)
            val temporary = vault.resolveSibling("accounts.vault.new")
            try {
                FileOutputStream(temporary.toFile()).use {
                    it.write(bytes)
                    it.fd.sync()
                }
                Files.move(
                    temporary,
                    vault,
                    StandardCopyOption.ATOMIC_MOVE,
                    StandardCopyOption.REPLACE_EXISTING,
                )
            } catch (failure: Exception) {
                Files.deleteIfExists(temporary)
                throw failure
            }
        }
    }

    override fun readKey(): ByteArray? = access { key.read() }

    override fun writeKey(bytes: ByteArray) {
        try {
            access { key.write(bytes) }
        } finally {
            bytes.fill(0)
        }
    }

    private inline fun <T> access(operation: () -> T): T {
        if (!user.isUserUnlocked) throw StorageException.Locked()
        return try {
            operation()
        } catch (_: DamagedItemException) {
            throw StorageException.Corrupt()
        } catch (_: Exception) {
            throw StorageException.Failed()
        }
    }
}
