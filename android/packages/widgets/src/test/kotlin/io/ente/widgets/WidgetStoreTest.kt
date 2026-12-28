package io.ente.widgets

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class WidgetStoreTest {
    @get:Rule val temporary = TemporaryFolder()

    private val folder by lazy { File(temporary.root, "widgets/friends") }
    private val store by lazy { WidgetStore(folder) }
    private val now = Instant.ofEpochSecond(1_000)
    private val later = now.plusSeconds(60)

    private fun publish(content: String, vararg files: Pair<String, String>) = runBlocking {
        store.publish(
            content,
            files.associate { (name, text) -> name to text.toByteArray() },
            later,
        )
    }

    private fun current(): WidgetSnapshot.Current =
        WidgetStore(folder).read(now) as WidgetSnapshot.Current

    private fun directories() = folder.listFiles { it.isDirectory }.orEmpty().toList()

    @Test
    fun readsWhatWasPublished() {
        assertEquals(WidgetSnapshot.Missing, store.read(now))
        publish("Mira ✨", "photo" to "lake", "avatar" to "face")
        val snapshot = current()
        assertEquals("Mira ✨", snapshot.content)
        assertEquals(setOf("photo", "avatar"), snapshot.files.keys)
        assertEquals("lake", snapshot.files.getValue("photo").readText())
        assertEquals("face", snapshot.files.getValue("avatar").readText())
    }

    @Test
    fun aSecondPublicationReplacesTheFirstAndItsFiles() {
        publish("first", "photo" to "lake", "avatar" to "face")
        val old = current().files.getValue("photo")
        publish("second", "photo" to "dog")
        assertFalse(old.exists())
        assertEquals("second", current().content)
        assertEquals("dog", current().files.getValue("photo").readText())
        assertEquals(setOf("photo"), current().files.keys)
        assertEquals(1, directories().size)
    }

    @Test
    fun leftoversOfAnInterruptedPublicationAreNeitherShownNorKept() {
        publish("first", "photo" to "lake")
        File(folder, "interrupted").mkdirs()
        File(folder, "interrupted/photo").writeText("half")
        File(folder, "manifest.new").writeText("half")
        assertEquals("first", current().content)
        publish("second")
        assertEquals("second", current().content)
        assertEquals(1, directories().size)
    }

    @Test
    fun expiresAtItsTime() {
        publish("first", "photo" to "lake")
        assertTrue(store.read(later.minusMillis(1)) is WidgetSnapshot.Current)
        assertEquals(WidgetSnapshot.Expired, store.read(later))
        assertEquals(WidgetSnapshot.Expired, store.read())
    }

    @Test
    fun nothingIsLeftAfterRevoking() = runBlocking {
        publish("first", "photo" to "lake")
        store.revoke()
        assertEquals(WidgetSnapshot.Missing, store.read(now))
        assertFalse(folder.exists())
        store.revoke()
        publish("second")
        assertEquals("second", current().content)
    }

    @Test
    fun aMissingFileOrADamagedManifestReadsAsNothingPublished() {
        publish("first", "photo" to "lake")
        current().files.getValue("photo").delete()
        assertEquals(WidgetSnapshot.Missing, store.read(now))

        publish("second", "photo" to "lake")
        val manifest = File(folder, "manifest")
        manifest.writeBytes(manifest.readBytes().copyOf(12))
        assertEquals(WidgetSnapshot.Missing, store.read(now))
    }

    @Test
    fun aCorruptedManifestReadsAsNothingPublished() {
        fun raw(write: DataOutputStream.() -> Unit): ByteArray =
            ByteArrayOutputStream().also { DataOutputStream(it).use(write) }.toByteArray()

        publish("good", "photo" to "lake")
        val valid = File(folder, "manifest").readBytes()
        val damaged =
            listOf(
                raw {
                    writeLong(later.toEpochMilli())
                    writeInt(-1)
                },
                raw {
                    writeLong(later.toEpochMilli())
                    writeInt(Int.MAX_VALUE)
                },
                raw {
                    writeLong(later.toEpochMilli())
                    writeInt(0)
                    writeInt(-1)
                },
                raw {
                    writeLong(later.toEpochMilli())
                    writeInt(0)
                    writeInt(Int.MAX_VALUE)
                },
                raw {
                    writeLong(later.toEpochMilli())
                    writeInt(0)
                    writeInt(1)
                    writeInt(-1)
                    writeInt(0)
                },
                raw {
                    writeLong(later.toEpochMilli())
                    writeInt(0)
                    writeInt(1)
                    writeInt(Int.MAX_VALUE)
                    writeInt(0)
                },
                valid + byteArrayOf(0),
            )
        val manifest = File(folder, "manifest")
        for (bytes in damaged) {
            manifest.writeBytes(bytes)
            assertEquals(WidgetSnapshot.Missing, store.read(now))
        }
    }

    @Test
    fun renewExtendsExpiryWithoutRewritingFiles() = runBlocking {
        store.renew(later)
        assertEquals(WidgetSnapshot.Missing, store.read(now))

        publish("first", "photo" to "lake")
        val before = current()
        assertEquals(later, before.expires)

        val extended = later.plusSeconds(120)
        store.renew(extended)
        val after = store.read(later) as WidgetSnapshot.Current
        assertEquals("first", after.content)
        assertEquals(before.files, after.files)
        assertEquals(extended, after.expires)
        assertEquals(1, directories().size)

        store.revoke()
        store.renew(extended)
        assertEquals(WidgetSnapshot.Missing, store.read(now))
    }
}
