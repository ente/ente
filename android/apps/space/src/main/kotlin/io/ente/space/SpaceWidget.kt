package io.ente.space

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import androidx.annotation.DrawableRes
import androidx.annotation.LayoutRes
import androidx.annotation.RequiresApi
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.unit.IntSize
import io.ente.widgets.WidgetSnapshot
import io.ente.widgets.WidgetStore
import io.ente.widgets.pinnedWidgets
import java.io.ByteArrayOutputStream
import java.io.File
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

private const val Note = "note"
private const val TapID = "tap"
private const val PostID = "post"
private const val AuthorID = "authorID"
private const val Name = "name"
private const val AvatarID = "avatarID"
private const val PictureIDs = "pictures"
private const val Username = "username"
private const val Author = "author"
private const val PostedAt = "postedAt"
private const val Videos = "videos"
private const val Album = "album"

private fun store(context: Context) = WidgetStore(context, "friends")

private fun encode(content: WidgetContent): String =
    when (content) {
        is WidgetContent.Note -> JSONObject().put(Note, content.text)
        is WidgetContent.Post ->
            JSONObject()
                .put(PostID, content.id)
                .put(AuthorID, content.authorID)
                .put(Name, content.name)
                .put(Username, content.username)
                .put(Author, content.author)
                .put(AvatarID, content.avatarID)
                .put(PictureIDs, JSONArray(content.pictures))
                .put(Videos, JSONArray(content.videos))
                .put(Album, content.isAlbum)
                .put(PostedAt, content.postedAt)
                .put(TapID, content.tap)
    }.toString()

// Null for what another version of the app has written in its own way.
private fun decode(text: String): WidgetContent? =
    try {
        val json = JSONObject(text)
        if (json.has(Note)) WidgetContent.Note(json.getString(Note))
        else {
            val pictures = json.getJSONArray(PictureIDs)
            val videos = json.getJSONArray(Videos)
            WidgetContent.Post(
                id = json.getString(PostID),
                authorID = json.getString(AuthorID),
                name = json.getString(Name),
                username = json.getString(Username),
                author = json.getString(Author),
                avatarID = json.getString(AvatarID),
                pictures = List(pictures.length(), pictures::getString),
                videos = List(videos.length(), videos::getBoolean),
                isAlbum = json.getBoolean(Album),
                postedAt = json.getLong(PostedAt),
                tap = json.getString(TapID),
            )
        }
    } catch (_: JSONException) {
        null
    }

// The picture a tap on the widget stands for, as long as the widget still shows that post.
internal fun widgetTap(context: Context, tapID: String, position: String): WidgetTap? {
    val snapshot = store(context).read() as? WidgetSnapshot.Current ?: return null
    val post = decode(snapshot.content) as? WidgetContent.Post ?: return null
    if (post.tap != tapID) return null
    val image = position.toIntOrNull()?.takeIf { it in post.pictures.indices } ?: return null
    return WidgetTap(post.authorID, post.id, image)
}

internal class SpaceWidgetHost(private val context: Context, private val pictures: Pictures) :
    WidgetHost {
    private val store = store(context)

    override val pins
        get() = SpaceWidget.pins

    override val stacks
        get() = stacksWidgets

    override val screen: IntSize
        get() = context.resources.displayMetrics.let { IntSize(it.widthPixels, it.heightPixels) }

    override fun isPinned() = context.pinnedWidgets(SpaceWidget::class.java).isNotEmpty()

    override fun text(line: Int): String = context.getString(line)

    override fun published(): Published =
        when (val snapshot = store.read()) {
            WidgetSnapshot.Missing -> Published.Nothing
            WidgetSnapshot.Expired -> Published.Expired
            is WidgetSnapshot.Current ->
                decode(snapshot.content)?.let { Published.Current(it, snapshot.expires) }
                    ?: Published.Nothing
        }

    override suspend fun publish(
        content: WidgetContent,
        files: Map<String, ByteArray>,
        expires: Instant,
    ) = store.publish(encode(content), files, expires)

    override suspend fun renew(expires: Instant) = store.renew(expires)

    override suspend fun revoke() = store.revoke()

    override suspend fun draw(firstCard: Boolean) =
        withContext(Dispatchers.IO) { SpaceWidget.refresh(context, firstCard) }

    override suspend fun jpeg(id: String, pixels: Int): ByteArray? {
        val picture = pictures.load(id, coverBox(pixels)) ?: return null
        return withContext(Dispatchers.Default) {
            val size = IntSize(picture.width, picture.height).within(pixels)
            val bytes = ByteArrayOutputStream()
            Bitmap.createScaledBitmap(picture.asAndroidBitmap(), size.width, size.height, true)
                .compress(Bitmap.CompressFormat.JPEG, 85, bytes)
            bytes.toByteArray()
        }
    }
}

class SpaceWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        draw(context, ids, firstCard = false)
    }

    // The first widget was added, or the last one removed.
    override fun onEnabled(context: Context) {
        WidgetRefresh.keep(context.applicationContext as SpaceApp)
        pins.value += 1
    }

    override fun onDisabled(context: Context) =
        WidgetRefresh.keep(context.applicationContext as SpaceApp)

    companion object {
        internal val pins = MutableStateFlow(0)

        fun requestPin(context: Context): Boolean {
            val manager = AppWidgetManager.getInstance(context)
            return manager.isRequestPinAppWidgetSupported &&
                manager.requestPinAppWidget(
                    ComponentName(context, SpaceWidget::class.java),
                    null,
                    null,
                )
        }

        internal fun refresh(context: Context, firstCard: Boolean) {
            val ids = context.pinnedWidgets(SpaceWidget::class.java)
            if (ids.isNotEmpty()) draw(context, ids, firstCard)
        }

        // The system and the app ask from different threads. One at a time, or a drawing begun
        // before a publication could land after the one that follows it, its files gone.
        @Synchronized
        private fun draw(context: Context, ids: IntArray, firstCard: Boolean) {
            val views = render(context)
            // The launcher keeps the place in a stack. A new post starts at its first picture.
            if (firstCard && views.layoutId == R.layout.widget_stack)
                views.setDisplayedChild(R.id.stack, 0)
            AppWidgetManager.getInstance(context).updateAppWidget(ids, views)
        }

        private fun render(context: Context): RemoteViews {
            val snapshot = store(context).read()
            if (snapshot == WidgetSnapshot.Expired)
                return note(context, context.getString(R.string.widget_expired), path = null)
            val current = snapshot as? WidgetSnapshot.Current
            return when (val content = current?.let { decode(it.content) }) {
                null -> note(context, context.getString(R.string.widget_select), "settings")
                is WidgetContent.Note -> note(context, content.text, "settings")
                is WidgetContent.Post -> post(context, content, current.files)
            }
        }

        private fun note(context: Context, text: String, path: String?): RemoteViews =
            RemoteViews(context.packageName, R.layout.widget_empty).apply {
                setTextViewText(R.id.message, text)
                setOnClickPendingIntent(android.R.id.background, tap(context, path))
            }

        private fun post(
            context: Context,
            content: WidgetContent.Post,
            files: Map<String, File>,
        ): RemoteViews {
            val count = content.pictures.size
            val avatar = files[WidgetAvatar]?.let { BitmapFactory.decodeFile(it.path) }
            val post = "post/${content.tap}"
            val label = description(context, content)
            if (!stacksWidgets || count == 1) {
                return picture(context, R.layout.widget_photo, content, files, avatar).apply {
                    setContentDescription(android.R.id.background, label)
                    if (content.videos.first()) badge(R.drawable.widget_video)
                    else if (content.isAlbum) badge(R.drawable.widget_album)
                    setOnClickPendingIntent(android.R.id.background, tap(context, "$post/0"))
                }
            }
            val cards = RemoteViews.RemoteCollectionItems.Builder().setHasStableIds(true)
            for (place in 1..count) {
                val position = place - 1
                val card = picture(context, R.layout.widget_card, content, files, avatar, position)
                card.setContentDescription(
                    android.R.id.background,
                    context.getString(R.string.widget_picture, label, place, count),
                )
                card.setTextViewText(
                    R.id.age,
                    context.getString(R.string.widget_place, age(context, content), place, count),
                )
                if (content.videos[position]) card.badge(R.drawable.widget_video)
                card.setOnClickFillInIntent(
                    android.R.id.background,
                    Intent().setData(link("$post/$position")),
                )
                cards.addItem(position.toLong(), card)
            }
            return RemoteViews(context.packageName, R.layout.widget_stack).apply {
                setRemoteAdapter(R.id.stack, cards.build())
                setPendingIntentTemplate(R.id.stack, cardTap(context))
            }
        }

        private fun picture(
            context: Context,
            @LayoutRes layout: Int,
            content: WidgetContent.Post,
            files: Map<String, File>,
            avatar: Bitmap?,
            position: Int = 0,
        ): RemoteViews =
            RemoteViews(context.packageName, layout).apply {
                val photo = files.getValue(widgetPhoto(position))
                setImageViewBitmap(R.id.photo, BitmapFactory.decodeFile(photo.path))
                setImageViewBitmap(R.id.avatar, avatar)
                setViewVisibility(R.id.avatar, if (avatar == null) View.GONE else View.VISIBLE)
                setTextViewText(R.id.author, content.author)
                setTextViewText(R.id.age, age(context, content))
                setViewVisibility(R.id.badge, View.GONE)
            }

        private fun RemoteViews.badge(@DrawableRes icon: Int) {
            setImageViewResource(R.id.badge, icon)
            setViewVisibility(R.id.badge, View.VISIBLE)
        }

        private fun age(context: Context, content: WidgetContent.Post) =
            context.shortAge(content.postedAt)

        private fun description(context: Context, content: WidgetContent.Post) =
            context.getString(
                R.string.widget_photo,
                content.name,
                content.username,
                age(context, content),
            )

        private fun link(path: String) = Uri.parse("entespacedemo://widget/$path")

        private fun tap(context: Context, path: String?): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).setAction(Intent.ACTION_MAIN)
            if (path != null) intent.setAction(Intent.ACTION_VIEW).setData(link(path))
            return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        }

        // The launcher fills in the link of the card that was tapped, so this one has to be
        // mutable.
        @RequiresApi(Build.VERSION_CODES.S)
        private fun cardTap(context: Context): PendingIntent =
            PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).setAction(Intent.ACTION_VIEW),
                PendingIntent.FLAG_MUTABLE,
            )
    }
}
