package io.ente.space

import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.bindings.FriendState
import io.ente.space.bindings.NewPhoto
import io.ente.space.bindings.Placeholder
import io.ente.space.bindings.SpaceException
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

private const val LocalID = "local-"

data class SpacePerson(
    val id: String,
    val name: String,
    val username: String,
    val avatar: String,
) {
    // Only friends can read each other's names, so a username stands in for anyone else's.
    val isStranger
        get() = name == "@$username"
}

data class SpacePost(
    val id: String,
    val author: SpacePerson,
    val images: List<String>,
    val caption: String,
    val createdAtMs: Long,
    val liked: Boolean,
    val likes: Int,
    val isNew: Boolean,
    val isVideo: Boolean,
    val unavailable: Boolean,
    val aspect: Float? = null,
    val videos: Set<String> = emptySet(),
)

data class WidgetTap(val authorID: String, val postID: String, val image: Int)

// `key` outlives the change of id when the server takes something that was already on screen.
data class SpaceComment(
    val id: String,
    val author: SpacePerson,
    val text: String,
    val key: String = id,
    val canDelete: Boolean = false,
)

data class SpaceQuote(val postID: String, val index: Int, val picture: String? = null)

data class SpaceMessage(
    val id: String,
    val author: SpacePerson,
    val text: String,
    val quote: SpaceQuote?,
    val loved: Boolean = false,
    val key: String = id,
)

enum class Load {
    Loading,
    Failed,
    Ready,
}

class Notice(@get:StringRes val text: Int, val name: String? = null)

class SpaceModel
internal constructor(
    widget: Set<String>,
    private val persistWidget: (Set<String>) -> Unit,
) {
    internal val guest = SpacePerson("", "", "", "")
    var me by mutableStateOf(guest)
        private set

    var friends by mutableStateOf(emptyList<SpacePerson>())
        private set

    var requests by mutableStateOf(emptyList<SpacePerson>())
        private set

    var sent by mutableStateOf(emptyList<SpacePerson>())
        private set

    private val wall = PostPages(emptyList()) { settled(it) }
    var posts
        get() = wall.posts
        private set(value) {
            wall.posts = value
        }

    private val own = PostPages(emptyList()) { settled(it) }
    private var ownOpened = false
    var ownPostsLoad by mutableStateOf(Load.Loading)
        private set

    // The feed mixes everyone's posts by time, so an older one of their own may not be loaded
    // there.
    val ownPosts
        get() =
            (posts.filter { it.author.id == me.id } + own.posts)
                .distinctBy { it.id }
                .filterNot { it.unavailable }
                .sortedByDescending { it.createdAtMs }

    var unreadIDs by mutableStateOf(emptySet<String>())
        private set

    var opening by mutableStateOf(Load.Loading)
        private set

    // How often the server has answered with the feed since this person signed in here.
    internal var refreshes by mutableIntStateOf(0)
        private set

    var notice by mutableStateOf<Notice?>(null)
    var deepLinkPost by mutableStateOf<WidgetTap?>(null)
    var deepLinkSettings by mutableStateOf(false)

    private var widget by mutableStateOf(widget)
    private val discussions = mutableStateMapOf<String, List<SpaceComment>>()
    private val discussionLoads = mutableStateMapOf<String, Load>()
    private val conversations = mutableStateMapOf<String, List<SpaceMessage>>()
    private val conversationLoads = mutableStateMapOf<String, Load>()
    private val earlier = mutableStateMapOf<String, String>()
    private val earlierLoads = mutableStateMapOf<String, Load>()
    private val latest = mutableStateMapOf<String, SpaceMessage>()
    private val visited = mutableStateMapOf<String, SpacePost>()
    private val picks = mutableMapOf<String, NewPhoto>()
    private var nextID = 0

    private var source: SpaceSource? = null
    private var scope: CoroutineScope? = null
    private var loading: Job? = null
    private var inForeground = false
    private var widgetTap: (() -> Unit)? = null
    private var openingWidget: Job? = null
    private var requestIDs = emptyMap<String, Long>()
    private var peopleLoads = 0
    private val likes = mutableMapOf<String, Boolean>()
    private val hearts = mutableMapOf<String, Boolean>()
    private val removed = mutableSetOf<String>()
    private val justPosted = mutableSetOf<String>()
    private val discussing = Mutex()
    private val chatting = Mutex()

    val hasMore
        get() = wall.next != null

    val moreLoad
        get() = wall.moreLoad

    val moreOwnLoad
        get() = own.moreLoad

    val ownPostsCursor
        get() = own.next

    val widgetIDs
        get() = confirmed(widget)

    val widgetPost
        get() = previewPost(widgetIDs)

    internal fun attach(source: SpaceSource, scope: CoroutineScope) {
        this.source = source
        this.scope = scope
        open()
    }

    internal fun detach() {
        scope?.cancel()
        scope = null
        source = null
        widgetTap = null
        openingWidget = null
        deepLinkPost = null
        deepLinkSettings = false
        refreshes = 0
        me = guest
        friends = emptyList()
        requests = emptyList()
        sent = emptyList()
        wall.clear()
        own.clear()
        ownOpened = false
        ownPostsLoad = Load.Loading
        unreadIDs = emptySet()
        opening = Load.Loading
        notice = null
        discussions.clear()
        discussionLoads.clear()
        conversations.clear()
        conversationLoads.clear()
        earlier.clear()
        earlierLoads.clear()
        latest.clear()
        visited.clear()
        picks.clear()
        requestIDs = emptyMap()
        likes.clear()
        hearts.clear()
        removed.clear()
        justPosted.clear()
    }

    fun open() {
        opening = Load.Loading
        loading = quietly { source ->
            try {
                val people = source.savedPeople()
                val feed = source.savedFeed()
                if (people != null && feed != null) {
                    show(people)
                    wall.show(SpaceFeed(feed, next = null))
                    ready()
                }
                load(source)
                ready()
            } catch (failure: SpaceException) {
                if (opening == Load.Loading) opening = Load.Failed
                throw failure
            }
        }
    }

    fun enterForeground() {
        inForeground = true
        loadNow()
    }

    // For a run in the background, which can be stopped part way. What it finds stays new until
    // someone has looked at it.
    internal suspend fun refresh(): Boolean {
        val before = refreshes
        loadNow()
        val loading = loading ?: return false
        try {
            loading.join()
        } finally {
            if (!inForeground) loading.cancel()
        }
        return refreshes > before
    }

    fun leaveForeground() {
        inForeground = false
        justPosted.clear()
        quietly { it.markFeedSeen() }
    }

    private fun loadNow() {
        if (loading?.isActive == true) return
        if (opening == Load.Ready) loading = quietly(::load) else open()
    }

    fun pullToRefresh(): Job? = quietly { source ->
        try {
            load(source)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException.Network) {
            notice = Notice(R.string.wall_offline)
        } catch (failure: SpaceException) {
            notice = Notice(failure.explanation)
        }
    }

    fun loadMore() {
        quietly { wall.loadMore(it::feed) }
    }

    fun openOwnPosts() {
        quietly(::loadOwnPosts)
    }

    fun loadMoreOwnPosts() {
        quietly { own.loadMore(it::ownPosts) }
    }

    internal fun placeholder(id: String): Placeholder? = source?.placeholder(id)

    internal suspend fun picture(id: String): ByteArray =
        picks[id]?.bytes ?: (source ?: throw SpaceException.Failed()).picture(id)

    internal fun show(person: SpacePerson) {
        me = person
        for (pages in listOf(wall, own)) {
            pages.posts =
                pages.posts.map { if (it.author.id == person.id) it.copy(author = person) else it }
        }
        for ((postID, comments) in discussions.toMap()) {
            discussions[postID] = comments.map {
                if (it.author.id == person.id) it.copy(author = person) else it
            }
        }
        for ((friendID, messages) in conversations.toMap()) {
            conversations[friendID] = messages.map {
                if (it.author.id == person.id) it.copy(author = person) else it
            }
        }
    }

    // A quoted post can be older than the pages of the feed that have loaded.
    fun post(id: String): SpacePost? =
        posts.firstOrNull { it.id == id } ?: own.posts.firstOrNull { it.id == id } ?: visited[id]

    // Keeps a post that has been opened, which a refresh can push off the pages that are loaded.
    fun visit(post: SpacePost) {
        visited[post.id] = post
    }

    // Null when it is gone.
    suspend fun findPost(authorID: String, postID: String): SpacePost? =
        post(postID) ?: fetchPost(authorID, postID)

    internal suspend fun fetchPost(authorID: String, postID: String): SpacePost? {
        val source = source ?: return null
        return try {
            settled(source.post(authorID, postID)).also { visited[postID] = it }
        } catch (_: SpaceException.NotFound) {
            visited.remove(postID)
            null
        }
    }

    suspend fun saveVideo(picture: String, path: String): Boolean {
        val source = source ?: return false
        return try {
            source.saveVideo(picture, path)
            true
        } catch (_: SpaceException.SignedOut) {
            false
        } catch (_: SpaceException) {
            notice = Notice(R.string.post_video_failed)
            false
        }
    }

    fun toggleLike(postID: String) {
        val post = post(postID) ?: return
        if (post.author.id == me.id || post.unavailable) return
        toggle(
            likes,
            postID,
            from = post.liked,
            R.string.wall_like_failed,
            show = { showLike(postID, it) },
            refresh = ::loadFeed,
        ) { source, like ->
            source.like(post, like)
        }
    }

    fun comments(postID: String) = discussions[postID].orEmpty()

    fun commentsLoad(postID: String) = discussionLoads[postID] ?: Load.Loading

    fun loadComments(postID: String) {
        val post = post(postID) ?: return
        quietly { source -> discussing.withLock { loadComments(source, post) } }
    }

    fun addComment(postID: String, text: String, onFailed: () -> Unit = {}) {
        val post = post(postID)
        if (text.isBlank() || post == null || post.unavailable) return
        val comment = SpaceComment(newID(), me, text.trim())
        discussions[postID] = comments(postID) + comment
        quietly { source ->
            discussing.withLock {
                val added = addComment(source, post, comment)
                if (added != null) {
                    discussions[postID] =
                        comments(postID)
                            .filterNot { it.id == added.id }
                            .map { if (it.id == comment.id) added.copy(key = comment.key) else it }
                } else {
                    discussions[postID] = comments(postID).filterNot { it.id == comment.id }
                    notice = Notice(R.string.post_comment_failed)
                    onFailed()
                }
            }
        }
    }

    fun deleteComment(postID: String, comment: SpaceComment) {
        val at = comments(postID).indexOf(comment)
        discussions[postID] = comments(postID) - comment
        change(
            R.string.post_comment_delete_failed,
            undo = { discussions[postID] = comments(postID).with(comment, at) { it.id } },
        ) { source ->
            discussing.withLock { source.deleteComment(postID, comment.id) }
            discussions[postID] = comments(postID).filterNot { it.id == comment.id }
        }
    }

    fun messages(friendID: String) = conversations[friendID].orEmpty()

    fun messagesLoad(friendID: String) = conversationLoads[friendID] ?: Load.Loading

    fun latestMessage(friendID: String) = latest[friendID]

    suspend fun loadMessages(friendID: String) {
        val source = source ?: return
        val friend = friends.firstOrNull { it.id == friendID } ?: return
        if (messagesLoad(friendID) == Load.Failed) conversationLoads[friendID] = Load.Loading
        try {
            chatting.withLock {
                val page = source.messages(friend, before = null)
                if (!isFriend(friendID)) return
                val shown = messages(friendID)
                val keys = shown.associate { it.id to it.key }
                val loaded =
                    page.messages.map {
                        it.copy(key = keys[it.id] ?: it.id, loved = hearts[it.id] ?: it.loved)
                    }
                // Keeps the older pages, unless so much has arrived that there is a gap.
                val start = shown.indexOfFirst { it.id == loaded.firstOrNull()?.id }
                if (start <= 0) showEarlier(friendID, page.earlier)
                conversations[friendID] =
                    shown.take(start.coerceAtLeast(0)) +
                        loaded +
                        shown.filter { it.id.startsWith(LocalID) }
            }
            conversationLoads[friendID] = Load.Ready
        } catch (_: SpaceException) {
            if (messagesLoad(friendID) == Load.Loading) conversationLoads[friendID] = Load.Failed
        }
    }

    // Null when nothing is older than what is shown.
    fun earlierLoad(friendID: String): Load? =
        if (friendID in earlier) earlierLoads[friendID] ?: Load.Loading else null

    // Changes with every page, even one that holds nothing to show.
    fun earlierPage(friendID: String): String? = earlier[friendID]

    suspend fun loadEarlier(friendID: String) {
        val source = source ?: return
        val friend = friends.firstOrNull { it.id == friendID } ?: return
        earlierLoads.remove(friendID)
        try {
            chatting.withLock {
                val before = earlier[friendID] ?: return
                val page = source.messages(friend, before)
                if (!isFriend(friendID)) return
                conversations[friendID] = page.messages + messages(friendID)
                showEarlier(friendID, page.earlier)
            }
        } catch (_: SpaceException) {
            earlierLoads[friendID] = Load.Failed
        }
    }

    private fun showEarlier(friendID: String, before: String?) {
        if (before == null) earlier.remove(friendID) else earlier[friendID] = before
    }

    fun quotedPost(quote: SpaceQuote): SpacePost? =
        post(quote.postID)?.takeIf { !it.unavailable && quote.index in it.images.indices }

    fun quotedPicture(quote: SpaceQuote): String? = quote.picture

    fun send(friendID: String, text: String, quote: SpaceQuote?, onFailed: () -> Unit = {}) {
        val friend = friends.firstOrNull { it.id == friendID }
        if (text.isBlank() || friend == null) return
        val post = quote?.let(::quotedPost)
        if (quote != null && post?.author?.id != friendID) return
        val message = SpaceMessage(newID(), me, text.trim(), quote)
        conversations[friendID] = messages(friendID) + message
        change(
            R.string.chat_send_failed,
            friend = friend,
            undo = {
                conversations[friendID] = messages(friendID).filterNot { it.id == message.id }
                onFailed()
            },
        ) { source ->
            chatting.withLock {
                val sent =
                    if (post == null) source.send(friend, message.text)
                    else source.reply(post, quote.picture, message.text)
                conversations[friendID] =
                    messages(friendID).map {
                        if (it.id == message.id) sent.copy(key = message.key) else it
                    }
                latest[friendID] = sent
            }
        }
    }

    // Only the person a message was sent to can leave a heart on it.
    fun toggleHeart(friendID: String, messageID: String) {
        val message = messages(friendID).firstOrNull { it.id == messageID } ?: return
        if (message.author.id == me.id) return
        toggle(
            hearts,
            messageID,
            from = message.loved,
            R.string.chat_heart_failed,
            friend = message.author,
            show = { showHeart(friendID, messageID, it) },
            refresh = ::loadPeople,
        ) { source, love ->
            chatting.withLock { source.love(messageID, love) }
        }
    }

    fun poke(friendID: String) {
        val friend = friends.firstOrNull { it.id == friendID } ?: return
        change(R.string.common_poke_failed, friend.name, friend, undo = {}) { it.poke(friendID) }
    }

    fun markRead(friendID: String) {
        ++peopleLoads
        unreadIDs = unreadIDs - friendID
        quietly { source ->
            source.markRead(friendID)
            loadPeople(source)
        }
    }

    // Returns false when the other person had already asked, which makes the two friends at once.
    suspend fun addFriend(username: String): Boolean {
        val source = source ?: throw SpaceException.SignedOut()
        val adding = checkNotNull(scope).async { source.addFriend(username).also { reload() } }
        return adding.await() == FriendState.REQUESTED
    }

    fun accept(friendID: String) {
        val at = requests.indexOfFirst { it.id == friendID }
        val person = requests.getOrNull(at) ?: return
        ++peopleLoads
        arrange(friends = friends + person)
        change(
            R.string.friends_accept_failed,
            friend = person,
            undo = {
                arrange(
                    friends = friends.filterNot { it.id == friendID },
                    requests = requests.with(person, at) { it.id },
                )
            },
        ) { source ->
            source.acceptRequest(requestIDs.getValue(friendID))
            reload()
        }
    }

    fun decline(friendID: String) {
        val at = requests.indexOfFirst { it.id == friendID }
        val person = requests.getOrNull(at) ?: return
        ++peopleLoads
        requests = requests - person
        change(
            R.string.friends_decline_failed,
            undo = { arrange(requests = requests.with(person, at) { it.id }) },
        ) { source ->
            source.removeRequest(requestIDs.getValue(friendID))
            quietly(::loadPeople)
        }
    }

    fun cancelRequest(friendID: String) {
        val at = sent.indexOfFirst { it.id == friendID }
        val person = sent.getOrNull(at) ?: return
        ++peopleLoads
        sent = sent - person
        change(
            R.string.friends_cancel_failed,
            undo = { arrange(sent = sent.with(person, at) { it.id }) },
        ) { source ->
            source.removeRequest(requestIDs.getValue(friendID))
            quietly(::loadPeople)
        }
    }

    fun unfriend(friendID: String) {
        val at = friends.indexOfFirst { it.id == friendID }
        val person = friends.getOrNull(at) ?: return
        ++peopleLoads
        friends = friends - person
        change(
            R.string.chat_remove_failed,
            person.name,
            undo = { arrange(friends = friends.with(person, at) { it.id }) },
        ) { source ->
            source.unfriend(friendID)
            forget(friendID)
            reload()
        }
    }

    internal fun pick(photo: NewPhoto): String = "picked/${++nextID}".also { picks[it] = photo }

    internal fun repick(id: String, photo: NewPhoto) {
        picks[id] = photo
    }

    internal fun dropPicks(ids: Collection<String>) {
        picks -= ids
    }

    fun publish(images: List<String>, caption: String, request: String): Deferred<Boolean> {
        val source = source ?: return CompletableDeferred(false)
        val photos = images.map(picks::getValue)
        return checkNotNull(scope).async { publish(source, photos, caption.trim(), request) }
    }

    fun removePost(postID: String) {
        val post = post(postID)?.takeIf { it.author.id == me.id } ?: return
        val at = posts.indexOf(post)
        posts = posts - post
        own.posts = own.posts.filterNot { it.id == postID }
        visited.remove(postID)
        removed += postID
        discussions.remove(postID)
        discussionLoads.remove(postID)
        change(
            R.string.post_remove_failed,
            undo = {
                removed -= postID
                own.posts += post
                if (at < 0) visited[postID] = post else posts = posts.with(post, at) { it.id }
            },
        ) { source ->
            source.deletePost(postID)
            reloadPosts()
        }
    }

    fun previewPost(ids: Set<String>): SpacePost? {
        val selected = confirmed(ids)
        return wall.firstPage.firstOrNull {
            it.author.id in selected && it.images.isNotEmpty() && !it.unavailable
        }
    }

    fun saveWidget(ids: Set<String>) {
        widget = confirmed(ids)
        persistWidget(widget)
    }

    internal fun openWidget(tap: WidgetTap?) {
        openingWidget?.cancel()
        when {
            opening != Load.Ready -> widgetTap = { openWidget(tap) }
            tap == null -> deepLinkSettings = true
            // The widget can show a post that is not on the pages that have loaded.
            else -> openingWidget = quietly {
                    try {
                        findPost(tap.authorID, tap.postID)
                        deepLinkPost = tap
                    } catch (failure: SpaceException.SignedOut) {
                        throw failure
                    } catch (failure: SpaceException) {
                        notice = Notice(failure.explanation)
                    }
                }
        }
    }

    private fun ready() {
        opening = Load.Ready
        widgetTap?.invoke()
        widgetTap = null
    }

    // Silent on failure. The runtime handles a login that has ended.
    private fun quietly(work: suspend (SpaceSource) -> Unit): Job? {
        val source = source ?: return null
        return scope?.launch {
            try {
                work(source)
            } catch (_: SpaceException) {}
        }
    }

    private fun change(
        @StringRes failed: Int,
        name: String? = null,
        friend: SpacePerson? = null,
        undo: () -> Unit,
        call: suspend (SpaceSource) -> Unit,
    ) = quietly { source ->
        try {
            call(source)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException.FriendNotReady) {
            undo()
            notice =
                friend?.let { Notice(R.string.friends_not_ready, it.username) }
                    ?: Notice(failed, name)
        } catch (_: SpaceException) {
            undo()
            notice = Notice(failed, name)
        }
    }

    private suspend fun load(source: SpaceSource) = coroutineScope {
        launch { loadPeople(source) }
        if (ownOpened) launch { loadOwnPosts(source) }
        loadFeed(source)
    }

    // Older pages may hold the posts of someone who has just come or gone.
    private fun reload() {
        wall.startOver()
        quietly(::load)
    }

    private suspend fun loadPeople(source: SpaceSource) {
        val load = ++peopleLoads
        val people = source.people()
        if (load == peopleLoads) show(people)
    }

    private suspend fun loadFeed(source: SpaceSource) {
        if (wall.load(source::feed)) refreshes += 1
    }

    private suspend fun loadOwnPosts(source: SpaceSource) {
        if (ownPostsLoad == Load.Failed) ownPostsLoad = Load.Loading
        try {
            if (!ownOpened) {
                ownOpened = true
                source.savedOwnPosts()?.let { own.show(SpaceFeed(it, next = null)) }
            }
            if (own.load(source::ownPosts)) ownPostsLoad = Load.Ready
        } catch (failure: SpaceException) {
            if (ownPostsLoad == Load.Loading) ownPostsLoad = Load.Failed
            throw failure
        }
    }

    private fun reloadPosts() {
        quietly(::loadFeed)
        if (ownOpened) quietly(::loadOwnPosts)
    }

    // One person is only ever in one of these, though the server gives them in three answers that
    // can overlap.
    private fun arrange(
        friends: List<SpacePerson> = this.friends,
        requests: List<SpacePerson> = this.requests,
        sent: List<SpacePerson> = this.sent,
    ) {
        val known = friends.mapTo(HashSet()) { it.id }
        this.friends = friends
        this.requests = requests.filter { known.add(it.id) }
        this.sent = sent.filter { known.add(it.id) }
    }

    private fun show(people: SpacePeople) {
        arrange(people.friends, people.requests, people.sent)
        unreadIDs = people.unreadIDs
        requestIDs = people.requestIDs
        latest.clear()
        latest.putAll(people.latest)
    }

    private fun settled(posts: List<SpacePost>) =
        posts.filterNot { it.id in removed }.map { settled(it) }

    private fun settled(post: SpacePost) =
        post.copy(
            liked = likes[post.id] ?: post.liked,
            isNew = post.isNew || post.id in justPosted,
        )

    // Taps can outrun the server, so one call runs at a time and the last tap decides.
    private fun toggle(
        wanted: MutableMap<String, Boolean>,
        id: String,
        from: Boolean,
        @StringRes failed: Int,
        friend: SpacePerson? = null,
        show: (Boolean) -> Unit,
        refresh: suspend (SpaceSource) -> Unit,
        send: suspend (SpaceSource, Boolean) -> Unit,
    ) {
        show(!from)
        val busy = wanted.put(id, !from) != null
        if (busy) return
        var settled = from
        change(
            failed,
            friend = friend,
            undo = {
                wanted.remove(id)
                show(settled)
            },
        ) { source ->
            while (wanted[id] != settled) {
                val next = wanted.getValue(id)
                send(source, next)
                settled = next
            }
            wanted.remove(id)
            quietly(refresh)
        }
    }

    private fun showHeart(friendID: String, messageID: String, loved: Boolean) {
        conversations[friendID] =
            messages(friendID).map { if (it.id == messageID) it.copy(loved = loved) else it }
    }

    private fun showLike(postID: String, liked: Boolean) {
        fun show(post: SpacePost) =
            if (post.id != postID || post.liked == liked) post
            else post.copy(liked = liked, likes = post.likes + if (liked) 1 else -1)
        posts = posts.map(::show)
        visited[postID]?.let { visited[postID] = show(it) }
    }

    private suspend fun loadComments(source: SpaceSource, post: SpacePost) {
        if (commentsLoad(post.id) == Load.Failed) discussionLoads[post.id] = Load.Loading
        try {
            val loaded = source.comments(post)
            val shown = comments(post.id)
            val keys = shown.associate { it.id to it.key }
            discussions[post.id] =
                loaded.map { it.copy(key = keys[it.id] ?: it.id) } +
                    shown.filter { it.id.startsWith(LocalID) }
            discussionLoads[post.id] = Load.Ready
        } catch (failure: SpaceException) {
            if (commentsLoad(post.id) == Load.Loading) discussionLoads[post.id] = Load.Failed
            throw failure
        }
    }

    // The server can take a comment and still fail to answer, so look for it before giving up.
    private suspend fun addComment(
        source: SpaceSource,
        post: SpacePost,
        comment: SpaceComment,
    ): SpaceComment? {
        val id = UUID.randomUUID().toString()
        try {
            source.addComment(post, id, comment.text)
            return comment.copy(id = id, canDelete = true)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException) {}
        discussionLoads[post.id] = Load.Loading
        try {
            loadComments(source, post)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException) {}
        return comments(post.id).firstOrNull { it.id == id }
    }

    private suspend fun publish(
        source: SpaceSource,
        photos: List<NewPhoto>,
        caption: String,
        request: String,
    ): Boolean =
        try {
            val post = source.publish(photos, caption, request)
            justPosted += post.id
            for (pages in listOf(wall, own)) {
                pages.posts = listOf(settled(post)) + pages.posts.filterNot { it.id == post.id }
            }
            reloadPosts()
            true
        } catch (_: SpaceException.SignedOut) {
            false
        } catch (_: SpaceException.PostLimit) {
            notice = Notice(R.string.compose_post_limit)
            false
        } catch (_: SpaceException) {
            notice = Notice(R.string.compose_failed)
            false
        }

    private fun forget(friendID: String) {
        posts = posts.filterNot { it.author.id == friendID }
        visited.values.removeAll { it.author.id == friendID }
        conversations.remove(friendID)
        conversationLoads.remove(friendID)
        earlier.remove(friendID)
        earlierLoads.remove(friendID)
        latest.remove(friendID)
    }

    private fun isFriend(id: String) = friends.any { it.id == id }

    private fun confirmed(ids: Set<String>) = ids.intersect(friends.map { it.id }) - me.id

    private fun newID() = "$LocalID${++nextID}"
}

private fun <T> List<T>.with(item: T, at: Int, id: (T) -> String): List<T> {
    val rest = filterNot { id(it) == id(item) }
    return rest.take(at) + item + rest.drop(at)
}
