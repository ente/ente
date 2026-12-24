package io.ente.auth.watch

import java.io.File
import java.io.FileOutputStream
import java.util.UUID

class DeviceFile(private val file: File) {
    val exists: Boolean get() = file.exists()
    fun read(): ByteArray? = if (file.exists()) file.readBytes() else null
    fun write(data: ByteArray) {
        require(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs())
        val temporary = File(file.parentFile, file.name + ".new")
        FileOutputStream(temporary).use { it.write(data); it.fd.sync() }
        check(temporary.renameTo(file))
    }
    fun remove() { check(!file.exists() || file.delete()) }
}

internal class VaultEpoch(file: File) {
    private val storage = DeviceFile(file)
    fun current(): String = storage.read()?.toString(Charsets.UTF_8) ?: advance()
    fun advance(): String = UUID.randomUUID().toString().also { storage.write(it.toByteArray()) }
}
