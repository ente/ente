package io.ente.space

import androidx.compose.ui.unit.IntSize
import java.time.Duration
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetPicturesTest {
    private fun post(pictures: Int) =
        SpacePost(
            "1",
            SpacePerson("mira", "Mira", "mirawalks", ""),
            List(pictures) { "photo/$it" },
            caption = "",
            createdAtMs = 0,
            liked = false,
            likes = 0,
            isNew = false,
            isVideo = false,
            unavailable = false,
        )

    @Test
    fun aWidgetCarriesTheFirstFivePicturesWhereItCanStackThem() {
        assertEquals(List(5) { "photo/$it" }, widgetPictures(post(7), stacks = true))
        assertEquals(listOf("photo/0", "photo/1"), widgetPictures(post(2), stacks = true))
        assertEquals(listOf("photo/0"), widgetPictures(post(1), stacks = true))
        assertEquals(listOf("photo/0"), widgetPictures(post(7), stacks = false))
    }

    @Test
    fun fiveCardsStayUnderHalfOfWhatAndroidAllows() {
        val shapes = listOf(IntSize(4000, 3000), IntSize(3000, 4000), IntSize(6000, 1000))
        val avatar = IntSize(512, 512).within(AvatarPixels)
        for (screen in listOf(IntSize(720, 1280), IntSize(1080, 2424), IntSize(1840, 2208))) {
            val allowed = 6L * screen.width * screen.height
            for (shape in shapes) {
                val card = shape.within(cardPixels(screen))
                val avatars = 5L * 4 * avatar.width * avatar.height
                assertTrue(5L * 4 * card.width * card.height + avatars < allowed / 2)
                val ratio = shape.width.toFloat() / shape.height
                assertEquals(ratio, card.width.toFloat() / card.height, ratio / 100)
            }
        }
        assertEquals(IntSize(300, 200), IntSize(300, 200).within(cardPixels(IntSize(1080, 2424))))
    }

    @Test
    fun aSinglePhotoAndAvatarStayUnderHalfOfWhatAndroidAllows() {
        val shapes =
            listOf(
                IntSize(864, 1920),
                IntSize(1920, 1080),
                IntSize(4000, 3000),
                IntSize(3000, 4000),
                IntSize(6000, 1000),
            )
        val avatar = IntSize(512, 512).within(AvatarPixels)
        assertEquals(IntSize(128, 128), avatar)
        assertEquals(IntSize(64, 64), IntSize(64, 64).within(AvatarPixels))
        val wideAvatar = IntSize(1920, 1080).within(AvatarPixels)
        assertTrue(wideAvatar.width * wideAvatar.height <= AvatarPixels)

        for (screen in
            listOf(
                IntSize(480, 854),
                IntSize(720, 1280),
                IntSize(1080, 2424),
                IntSize(1840, 2208),
            )) {
            val allowed = 6L * screen.width * screen.height
            for (shape in shapes) {
                val photo = shape.within(photoPixels(screen))
                val total = 4L * photo.width * photo.height + 4L * avatar.width * avatar.height
                assertTrue(total < allowed / 2)
                val ratio = shape.width.toFloat() / shape.height
                assertEquals(ratio, photo.width.toFloat() / photo.height, ratio / 100)
            }
        }
        assertEquals(IntSize(300, 200), IntSize(300, 200).within(photoPixels(IntSize(480, 854))))
    }

    @Test
    fun whatIsPublishedIsRenewedAfterSixHours() {
        val published = Instant.ofEpochSecond(1_000)
        val expires = published + Duration.ofHours(24)
        assertFalse(runsOutSoon(expires, published))
        assertFalse(runsOutSoon(expires, published + Duration.ofHours(6)))
        assertTrue(runsOutSoon(expires, published + Duration.ofHours(6) + Duration.ofMillis(1)))
    }
}
