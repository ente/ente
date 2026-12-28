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
import androidx.annotation.ChecksSdkIntAtLeast
import androidx.annotation.DrawableRes
import androidx.annotation.LayoutRes
import androidx.annotation.RequiresApi
import androidx.compose.ui.unit.IntSize
import io.ente.widgets.WidgetRefreshService
import io.ente.widgets.WidgetSnapshot
import io.ente.widgets.WidgetStore
import io.ente.widgets.keepRefreshing
import io.ente.widgets.pinnedWidgets
import java.io.File
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal const val MostWidgetPictures = 5
internal const val AvatarPixels = 128 * 128
internal const val WidgetAvatar = "avatar"
private const val JobID = 1

@get:ChecksSdkIntAtLeast(api = Build.VERSION_CODES.S)
internal val stacksWidgets: Boolean
    get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

internal fun widgetPhoto(position: Int) = "photo$position"

internal fun widgetStore(context: Context) = WidgetStore(context, "friends")

internal fun IntSize.within(pixels: Int): IntSize {
    val scale = sqrt(pixels / (width.toFloat() * height)).coerceAtMost(1f)
    return IntSize(
        (width * scale).toInt().coerceAtLeast(1),
        (height * scale).toInt().coerceAtLeast(1),
    )
}

internal fun coverBox(pixels: Int): IntSize =
    sqrt(pixels.toFloat()).roundToInt().let { IntSize(it, it) }

internal sealed interface WidgetContent {
    data class Note(val text: String) : WidgetContent

    data class Post(
        val id: Long,
        val authorID: String,
        val name: String,
        val username: String,
        val author: String,
        val avatarID: String,
        val pictures: List<String>,
        val videos: List<Boolean>,
        val isAlbum: Boolean,
        val postedAt: Long,
        val tap: String = "",
    ) : WidgetContent
}

internal fun encodeWidget(content: WidgetContent): String =
    when (content) {
        is WidgetContent.Note -> JSONObject().put("note", content.text)
        is WidgetContent.Post ->
            JSONObject()
                .put("post", content.id)
                .put("authorID", content.authorID)
                .put("name", content.name)
                .put("username", content.username)
                .put("author", content.author)
                .put("avatarID", content.avatarID)
                .put("pictures", JSONArray(content.pictures))
                .put("videos", JSONArray(content.videos))
                .put("album", content.isAlbum)
                .put("postedAt", content.postedAt)
                .put("tap", content.tap)
    }.toString()

internal fun decodeWidget(text: String): WidgetContent? =
    try {
        val json = JSONObject(text)
        if (json.has("note")) {
            WidgetContent.Note(json.getString("note"))
        } else {
            val pictures = json.getJSONArray("pictures")
            val videos = json.getJSONArray("videos")
            WidgetContent.Post(
                id = json.getLong("post"),
                authorID = json.getString("authorID"),
                name = json.getString("name"),
                username = json.getString("username"),
                author = json.getString("author"),
                avatarID = json.getString("avatarID"),
                pictures = List(pictures.length(), pictures::getString),
                videos = List(videos.length(), videos::getBoolean),
                isAlbum = json.getBoolean("album"),
                postedAt = json.getLong("postedAt"),
                tap = json.getString("tap"),
            )
        }
    } catch (_: JSONException) {
        null
    }

internal fun widgetTap(context: Context, tapID: String, position: String): WidgetTap? {
    val snapshot = widgetStore(context).read() as? WidgetSnapshot.Current ?: return null
    val post = decodeWidget(snapshot.content) as? WidgetContent.Post ?: return null
    if (post.tap != tapID) return null
    val image = position.toIntOrNull()?.takeIf { it in post.pictures.indices } ?: return null
    return WidgetTap(post.authorID, post.id, image)
}

class WidgetRefresh : WidgetRefreshService() {
    override suspend fun refresh() {
        (application as SpaceApp).account.refreshWidget()
    }

    companion object {
        internal fun keep(app: SpaceApp) {
            app.keepRefreshing(
                SpaceWidget::class.java,
                WidgetRefresh::class.java,
                JobID,
                wanted = app.hasWidgetFriends,
            )
        }
    }
}

class SpaceWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        draw(context, ids, firstCard = false)
    }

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

        @Synchronized
        private fun draw(context: Context, ids: IntArray, firstCard: Boolean) {
            val views = render(context)
            if (firstCard && views.layoutId == R.layout.widget_stack) {
                views.setDisplayedChild(R.id.stack, 0)
            }
            AppWidgetManager.getInstance(context).updateAppWidget(ids, views)
        }

        private fun render(context: Context): RemoteViews {
            val snapshot = widgetStore(context).read()
            if (snapshot == WidgetSnapshot.Expired) {
                return note(context, context.getString(R.string.widget_expired), path = null)
            }
            val current = snapshot as? WidgetSnapshot.Current
            return when (val content = current?.let { decodeWidget(it.content) }) {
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
