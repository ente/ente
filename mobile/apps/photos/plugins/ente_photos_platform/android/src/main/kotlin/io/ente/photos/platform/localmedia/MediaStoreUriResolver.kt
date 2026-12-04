package io.ente.photos.platform.localmedia

import android.content.ContentResolver
import android.content.ContentUris
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import androidx.annotation.RequiresApi

internal class MediaStoreUriResolver(
    private val contentResolver: ContentResolver,
) {
    @RequiresApi(Build.VERSION_CODES.R)
    fun resolve(
        localIds: List<String>,
        includeTrashed: Boolean = true,
    ): ResolvedMediaBatch {
        val uniqueIds = LinkedHashSet(localIds)
        if (uniqueIds.isEmpty()) {
            return ResolvedMediaBatch(existing = emptyList(), missingIds = emptyList())
        }

        val idToLong = LinkedHashMap<String, Long>(uniqueIds.size)
        val numericIds = ArrayList<Long>(uniqueIds.size)
        for (rawId in uniqueIds) {
            val numericId = rawId.toLongOrNull()?.takeIf { it >= 0 } ?: continue
            idToLong[rawId] = numericId
            numericIds.add(numericId)
        }

        val resolvedByNumericId = HashMap<Long, Uri>(numericIds.size)
        if (numericIds.isNotEmpty()) {
            val filesUri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
            val projection = arrayOf(
                MediaStore.Files.FileColumns._ID,
                MediaStore.Files.FileColumns.MEDIA_TYPE,
            )
            // Chunk below SQLite's 999 bind-variable limit and avoid DATA/FUSE checks.
            for (chunk in numericIds.chunked(QUERY_CHUNK_SIZE)) {
                val placeholders = chunk.joinToString(",") { "?" }
                val selection = "${MediaStore.Files.FileColumns._ID} IN ($placeholders)"
                val selectionArgs = chunk.map { it.toString() }.toTypedArray()
                val queryArgs = Bundle().apply {
                    putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
                    putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, selectionArgs)
                    putInt(
                        MediaStore.QUERY_ARG_MATCH_TRASHED,
                        if (includeTrashed) MediaStore.MATCH_INCLUDE else MediaStore.MATCH_EXCLUDE,
                    )
                }
                val cursor = contentResolver.query(filesUri, projection, queryArgs, null)
                    ?: throw IllegalStateException("MediaStore query returned no cursor")
                cursor.use {
                    val idColumn = it.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
                    val mediaTypeColumn =
                        it.getColumnIndexOrThrow(MediaStore.Files.FileColumns.MEDIA_TYPE)
                    while (it.moveToNext()) {
                        val id = it.getLong(idColumn)
                        val mediaType = it.getInt(mediaTypeColumn)
                        uriForMediaType(id, mediaType)?.let { uri ->
                            resolvedByNumericId[id] = uri
                        }
                    }
                }
            }
        }

        val existing = ArrayList<ResolvedMediaAsset>(uniqueIds.size)
        val missingIds = ArrayList<String>()
        for (rawId in uniqueIds) {
            val numericId = idToLong[rawId]
            val uri = numericId?.let { resolvedByNumericId[it] }
            if (uri != null) {
                existing.add(ResolvedMediaAsset(id = rawId, uri = uri))
            } else {
                missingIds.add(rawId)
            }
        }
        return ResolvedMediaBatch(existing = existing, missingIds = missingIds)
    }

    private fun uriForMediaType(id: Long, mediaType: Int): Uri? =
        when (mediaType) {
            MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE ->
                ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)

            MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO ->
                ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)

            MediaStore.Files.FileColumns.MEDIA_TYPE_AUDIO ->
                ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)

            else -> null
        }

    private companion object {
        const val QUERY_CHUNK_SIZE = 500
    }
}
