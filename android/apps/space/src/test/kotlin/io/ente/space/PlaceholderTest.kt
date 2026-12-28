package io.ente.space

import org.junit.Assert.assertEquals
import org.junit.Test

class PlaceholderTest {
    @Test
    fun fourBytesBecomeOneColour() {
        val rgba = listOf(0x11, 0x22, 0x33, 0xFF, 0xF0, 0x80, 0x01, 0x7F).map { it.toByte() }
        assertEquals(
            listOf(0xFF112233, 0x7FF08001).map { it.toInt() },
            argb(rgba.toByteArray()).toList(),
        )
    }
}
