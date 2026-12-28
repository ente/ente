package io.ente.space

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.bindings.SpaceException

// Posts that the server gives a page at a time, newest first.
internal class PostPages(
    posts: List<SpacePost>,
    private val settled: (List<SpacePost>) -> List<SpacePost>,
) {
    var posts by mutableStateOf(posts)
    var next by mutableStateOf<String?>(null)
        private set

    // How the last page that was asked for went.
    var moreLoad by mutableStateOf(Load.Ready)
        private set

    // Older pages come and go with the scrolling, so what must not depend on that looks here.
    private var firstPageIDs by mutableStateOf<Set<String>>(posts.mapTo(HashSet()) { it.id })
    val firstPage
        get() = posts.filter { it.id in firstPageIDs }

    private var paged = false
    private var loads = 0

    // False when a later load has overtaken this one.
    suspend fun load(fetch: suspend (cursor: String?) -> SpaceFeed): Boolean {
        val load = ++loads
        val page = fetch(null)
        if (load != loads) return false
        show(page)
        paged = true
        if (moreLoad == Load.Failed) moreLoad = Load.Ready
        return true
    }

    suspend fun loadMore(fetch: suspend (cursor: String?) -> SpaceFeed) {
        val cursor = next
        if (cursor == null || moreLoad == Load.Loading) return
        moreLoad = Load.Loading
        try {
            val page = fetch(cursor)
            if (cursor == next) {
                val shown = posts.mapTo(HashSet()) { it.id }
                posts = posts + settled(page.posts.filter { it.id !in shown })
                next = page.next
            }
            moreLoad = Load.Ready
        } catch (failure: SpaceException) {
            moreLoad = Load.Failed
            throw failure
        }
    }

    // Keeps the older pages that someone has already scrolled through.
    fun show(page: SpaceFeed) {
        val fresh = settled(page.posts)
        firstPageIDs = fresh.mapTo(HashSet()) { it.id }
        val last = page.posts.lastOrNull()?.id
        val at = posts.indexOfFirst { it.id == last }
        if (paged && at >= 0) {
            posts = fresh + posts.drop(at + 1)
        } else {
            posts = fresh
            next = page.next
        }
    }

    // The next load replaces every page.
    fun startOver() {
        paged = false
    }

    fun clear() {
        posts = emptyList()
        firstPageIDs = emptySet()
        next = null
        paged = false
        moreLoad = Load.Ready
    }
}
