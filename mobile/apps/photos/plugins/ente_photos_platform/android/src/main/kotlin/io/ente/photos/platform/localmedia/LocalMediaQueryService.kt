package io.ente.photos.platform.localmedia

import android.content.ContentResolver
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore

internal class LocalMediaQueryService(
    private val contentResolver: ContentResolver,
) {
    fun assetExists(localId: String): Boolean? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return null
        }
        val parsedId = requireNotNull(localId.toLongOrNull())
        require(parsedId >= 0)
        val uri = MediaStore.Files.getContentUri("external")
        val projection = arrayOf(MediaStore.Files.FileColumns._ID)
        val selection = "${MediaStore.Files.FileColumns._ID} = ?"
        val selectionArgs = arrayOf(parsedId.toString())
        val queryArgs = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, selectionArgs)
            putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
            putBoolean(MediaStore.QUERY_ARG_INCLUDE_RECENTLY_UNMOUNTED_VOLUMES, true)
        }
        val cursor = contentResolver.query(uri, projection, queryArgs, null)
            ?: throw IllegalStateException("MediaStore query returned no cursor")
        return cursor.use { it.moveToFirst() }
    }
}
