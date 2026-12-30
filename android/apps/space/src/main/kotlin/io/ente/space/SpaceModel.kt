package io.ente.space

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.bindings.Comment
import io.ente.space.bindings.CommentReaction
import io.ente.space.bindings.Feed
import io.ente.space.bindings.Friend
import io.ente.space.bindings.FriendRequest
import io.ente.space.bindings.FriendState
import io.ente.space.bindings.LastMessage
import io.ente.space.bindings.Message
import io.ente.space.bindings.NewPhoto
import io.ente.space.bindings.People
import io.ente.space.bindings.Person
import io.ente.space.bindings.Placeholder
import io.ente.space.bindings.Post
import io.ente.space.bindings.Quote
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.SpaceLogin
import io.ente.space.bindings.isValidEmoji
import io.ente.space.bindings.placeholder as decodePlaceholder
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

private class WantedReaction(var emoji: String?, var settled: String? = null)

private class DeletingComment(val postID: Long, var comment: Comment)

sealed interface PostDraft {
    data class Comment(val postID: Long) : PostDraft

    data class Reply(val postID: Long) : PostDraft
}

private class PostPages(private val settled: (List<Post>) -> List<Post>) {
    var posts by mutableStateOf(emptyList<Post>())
    var next by mutableStateOf<String?>(null)
        private set

    var moreLoad by mutableStateOf(Load.Ready)
        private set

    private var firstPageIDs by mutableStateOf<Set<Long>>(emptySet())
    val firstPage
        get() = posts.filter { it.id in firstPageIDs }

    private var paged = false
    private var loads = 0

    suspend fun load(fetch: suspend (cursor: String?) -> Feed): Boolean {
        val load = ++loads
        val page = fetch(null)
        if (load != loads) return false
        show(page)
        paged = true
        if (moreLoad == Load.Failed) moreLoad = Load.Ready
        return true
    }

    suspend fun loadMore(fetch: suspend (cursor: String?) -> Feed) {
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

    fun show(page: Feed) {
        val fresh = settled(page.posts)
        firstPageIDs = fresh.mapTo(HashSet()) { it.id }
        val last = page.posts.lastOrNull()?.id
        val at = posts.indexOfFirst { it.id == last }
        if (paged && page.next != null && at >= 0) {
            posts = fresh + posts.drop(at + 1)
        } else {
            posts = fresh
            next = page.next
        }
    }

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

class SpaceModel
internal constructor(
    widget: Set<String>,
    private val persistWidget: (Set<String>) -> Unit,
) {
    private val guest = Person("", "", null, null)
    var me by mutableStateOf(guest)
        private set

    var friends by mutableStateOf(emptyList<Friend>())
        private set

    var requests by mutableStateOf(emptyList<FriendRequest>())
        private set

    var sent by mutableStateOf(emptyList<FriendRequest>())
        private set

    private val wall = PostPages(::settled)
    var posts
        get() = wall.posts
        private set(value) {
            wall.posts = value
        }

    private val own = PostPages(::settled)
    private var ownOpened = false
    var ownPostsLoad by mutableStateOf(Load.Loading)
        private set

    val ownPosts
        get() =
            (posts.filter { it.author.id == me.id } + own.posts)
                .distinctBy { it.id }
                .filter { it.readable }
                .sortedByDescending { it.createdAtMs }

    var opening by mutableStateOf(Load.Loading)
        private set

    internal var refreshes by mutableIntStateOf(0)
        private set

    var notice by mutableStateOf<Notice?>(null)
    var deepLinkPost by mutableStateOf<WidgetTap?>(null)
    var deepLinkSettings by mutableStateOf(false)
    var pendingPush by mutableStateOf<PushTap?>(null)

    private var widget by mutableStateOf(widget)
    private val discussions = mutableStateMapOf<Long, List<Comment>>()
    private val discussionLoads = mutableStateMapOf<Long, Load>()
    private val conversations = mutableStateMapOf<String, List<Message>>()
    private val conversationLoads = mutableStateMapOf<String, Load>()
    private val earlier = mutableStateMapOf<String, String>()
    private val earlierLoads = mutableStateMapOf<String, Load>()
    private val messageKeys = mutableMapOf<String, String>()
    private val sendingComments = mutableSetOf<String>()
    private val visited = mutableStateMapOf<Long, Post>()
    internal val unsent = mutableStateMapOf<PostDraft, String>()
    private val thumbHashes = mutableMapOf<String, String>()
    private val picks = mutableMapOf<String, NewPhoto>()
    private var nextID = 0

    private var account: SpaceAccount? = null
    private var login: SpaceLogin? = null
    private var scope: CoroutineScope? = null
    private var loading: Job? = null
    private var inForeground = false
    private var widgetTap: (() -> Unit)? = null
    private var openingWidget: Job? = null
    private var peopleLoads = 0
    private val likes = mutableMapOf<Long, Boolean>()
    private val reactions = mutableMapOf<String, WantedReaction>()
    private val commentReactions = mutableMapOf<String, WantedReaction>()
    private val removingCommentReactions = mutableMapOf<Pair<String, String>, CommentReaction>()
    private val deletingComments = mutableMapOf<String, DeletingComment>()
    private val removed = mutableSetOf<Long>()
    private val justPosted = mutableSetOf<Long>()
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

    val unreadCount
        get() = friends.count { it.unread }

    val widgetIDs
        get() = confirmed(widget)

    internal fun attach(account: SpaceAccount, login: SpaceLogin, scope: CoroutineScope) {
        this.account = account
        this.login = login
        this.scope = scope
        open()
    }

    internal fun detach() {
        scope?.cancel()
        scope = null
        account = null
        login = null
        widgetTap = null
        openingWidget = null
        deepLinkPost = null
        deepLinkSettings = false
        pendingPush = null
        refreshes = 0
        me = guest
        friends = emptyList()
        requests = emptyList()
        sent = emptyList()
        wall.clear()
        own.clear()
        ownOpened = false
        ownPostsLoad = Load.Loading
        opening = Load.Loading
        notice = null
        discussions.clear()
        discussionLoads.clear()
        conversations.clear()
        conversationLoads.clear()
        earlier.clear()
        earlierLoads.clear()
        messageKeys.clear()
        sendingComments.clear()
        visited.clear()
        unsent.clear()
        thumbHashes.clear()
        picks.clear()
        likes.clear()
        reactions.clear()
        commentReactions.clear()
        removingCommentReactions.clear()
        deletingComments.clear()
        removed.clear()
        justPosted.clear()
    }

    fun open() {
        opening = Load.Loading
        loading = quietly { login ->
            try {
                val people = ask { login.cachedPeople() }
                val feed = ask { login.cachedFeed() }
                if (people != null && feed != null) {
                    show(people)
                    wall.show(Feed(feed, next = null))
                    ready()
                }
                load(login)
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

    internal suspend fun refresh(): Boolean {
        val before = refreshes
        loadNow()
        val job = loading ?: return false
        try {
            job.join()
        } finally {
            if (!inForeground) job.cancel()
        }
        return refreshes > before
    }

    fun leaveForeground() {
        inForeground = false
        justPosted.clear()
        quietly { ask { it.markFeedSeen() } }
    }

    private fun loadNow() {
        if (loading?.isActive == true) return
        if (opening == Load.Ready) loading = quietly(::load) else open()
    }

    fun pullToRefresh(): Job? = quietly { login ->
        try {
            load(login)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException.Network) {
            notice = Notice(Strings.wallOffline)
        } catch (_: SpaceException) {
            notice = Notice(Strings.commonError)
        }
    }

    fun loadMore() {
        quietly { login -> wall.loadMore { cursor -> ask { login.feed(cursor) } } }
    }

    fun openOwnPosts() {
        quietly(::loadOwnPosts)
    }

    fun loadMoreOwnPosts() {
        quietly { login -> own.loadMore { cursor -> ask { login.ownPosts(cursor) } } }
    }

    internal fun placeholder(id: String): Placeholder? = thumbHashes[id]?.let(::decodePlaceholder)

    internal suspend fun picture(id: String): ByteArray =
        picks[id]?.bytes ?: ask { activeLogin().picture(id) }

    internal fun show(person: Person) {
        me = person
        for (pages in listOf(wall, own)) {
            pages.posts =
                pages.posts.map { if (it.author.id == person.id) it.copy(author = person) else it }
        }
        for ((postID, list) in discussions.toMap()) {
            discussions[postID] = list.map { comment ->
                val updatedReactions =
                    comment.reactions.map { reaction ->
                        if (reaction.actor.id == person.id) reaction.copy(actor = person)
                        else reaction
                    }
                if (comment.author.id == person.id) {
                    comment.copy(author = person, reactions = updatedReactions)
                } else {
                    comment.copy(reactions = updatedReactions)
                }
            }
        }
    }

    fun post(id: Long): Post? =
        posts.firstOrNull { it.id == id } ?: own.posts.firstOrNull { it.id == id } ?: visited[id]

    fun visit(post: Post) {
        visited[post.id] = post
    }

    suspend fun findPost(authorID: String, postID: Long): Post? =
        post(postID) ?: fetchPost(authorID, postID)

    internal suspend fun verifyPost(authorID: String, postID: Long): PostCheckResult {
        val current = login ?: return PostCheckResult.Offline
        return try {
            val loaded = ask { current.post(authorID, postID) }
            if (login !== current) return PostCheckResult.Offline
            val fresh = settled(loaded)
            visited[postID] = fresh
            wall.posts = wall.posts.map { if (it.id == postID) fresh else it }
            own.posts = own.posts.map { if (it.id == postID) fresh else it }
            PostCheckResult.Found(fresh)
        } catch (_: SpaceException.NotFound) {
            if (login !== current) return PostCheckResult.Offline
            visited.remove(postID)
            wall.posts = wall.posts.filterNot { it.id == postID }
            own.posts = own.posts.filterNot { it.id == postID }
            PostCheckResult.Unavailable
        } catch (_: SpaceException.Network) {
            PostCheckResult.Offline
        } catch (_: SpaceException) {
            PostCheckResult.Offline
        }
    }

    internal fun refreshPeople() {
        quietly(::loadPeople)
    }

    internal suspend fun refreshPeopleNow() {
        val current = login ?: return
        try {
            loadPeople(current)
        } catch (_: SpaceException) {}
    }

    internal fun openPush(tap: PushTap) {
        pendingPush = tap
    }

    internal fun refreshForPush(event: PushEvent) {
        val current = login ?: return
        scope?.launch {
            try {
                when (event.kind) {
                    "message_sent",
                    "post_replied",
                    "message_liked" -> {
                        loadPeople(current)
                        loadMessages(event.actorSpaceId)
                    }
                    "post_liked" -> {
                        val authorId = event.postSpaceId
                        val postId = event.postId
                        if (authorId != null && postId != null) {
                            verifyPost(authorId, postId)
                        } else {
                            load(current)
                        }
                    }
                    "comment",
                    "comment_reply",
                    "comment_reaction" -> event.postId?.let { loadComments(it) }
                    "friend_requested",
                    "friend_added" -> loadPeople(current)
                    "post_created",
                    "poke_sent" -> load(current)
                    else -> load(current)
                }
            } catch (_: SpaceException) {}
        }
    }

    internal suspend fun fetchPost(authorID: String, postID: Long): Post? {
        val current = login ?: return null
        return try {
            val loaded = ask { current.post(authorID, postID) }
            settled(loaded).also { visited[postID] = it }
        } catch (_: SpaceException.NotFound) {
            visited.remove(postID)
            null
        }
    }

    suspend fun saveVideo(picture: String, path: String): Boolean {
        val current = login ?: return false
        return try {
            ask { current.saveVideo(picture, path) }
            true
        } catch (_: SpaceException.SignedOut) {
            false
        } catch (_: SpaceException) {
            notice = Notice(Strings.postVideoFailed)
            false
        }
    }

    fun takeUnsent(draft: PostDraft): String? = unsent.remove(draft)

    fun keepUnsent(draft: PostDraft, text: String) {
        if (text.isNotBlank()) unsent[draft] = text
    }

    private fun giveBack(draft: PostDraft, text: String) {
        unsent[draft] = unsent[draft]?.let { "$text\n$it" } ?: text
    }

    fun toggleLike(postID: Long) {
        val target = post(postID) ?: return
        if (target.author.id == me.id || !target.readable) return
        val from = target.liked
        val next = !from
        showLike(postID, next)
        if (likes.put(postID, next) != null) return
        var settled = from
        change(
            Strings.wallLikeFailed,
            undo = {
                likes.remove(postID)
                showLike(postID, settled)
            },
        ) { current ->
            while (likes[postID] != settled) {
                val wanted = likes.getValue(postID)
                ask { current.like(target.author.id, postID, wanted) }
                settled = wanted
            }
            likes.remove(postID)
            quietly(::loadFeed)
        }
    }

    fun comments(postID: Long): List<Comment> = discussions[postID].orEmpty()

    fun isSendingComment(id: String): Boolean = id in sendingComments

    fun commentsLoad(postID: Long): Load = discussionLoads[postID] ?: Load.Loading

    fun loadComments(postID: Long) {
        val target = post(postID) ?: return
        quietly { login -> discussing.withLock { loadComments(login, target) } }
    }

    fun addComment(postID: Long, text: String, onFailed: () -> Unit = {}) {
        val target = post(postID)
        if (text.isBlank() || target == null || !target.readable) return
        val id = UUID.randomUUID().toString()
        val trimmed = text.trim()
        val placeholder =
            Comment(
                id,
                me,
                trimmed,
                System.currentTimeMillis(),
                canDelete = false,
                reactions = emptyList(),
            )
        sendingComments += id
        discussions[postID] = comments(postID) + placeholder
        quietly { login ->
            discussing.withLock {
                if (this.login !== login) return@withLock
                if (postID !in discussions) {
                    sendingComments -= id
                    return@withLock
                }
                val added = addComment(login, target, placeholder)
                if (this.login !== login) return@withLock
                sendingComments -= id
                if (postID !in discussions) return@withLock
                if (added != null) {
                    discussions[postID] = comments(postID).map { if (it.id == id) added else it }
                } else {
                    discussions[postID] = comments(postID).filterNot { it.id == id }
                    giveBack(PostDraft.Comment(postID), trimmed)
                    notice = Notice(Strings.postCommentFailed)
                    onFailed()
                }
            }
        }
    }

    fun deleteComment(postID: Long, comment: Comment) {
        if (comment.id in deletingComments) return
        val at = comments(postID).indexOfFirst { it.id == comment.id }
        if (at < 0) return
        val fallback = confirmedComment(comments(postID)[at])
        deletingComments[comment.id] = DeletingComment(postID, fallback)
        commentReactions.remove(comment.id)
        removingCommentReactions.keys.removeAll { it.first == comment.id }
        discussions[postID] = comments(postID).filterNot { it.id == comment.id }
        change(
            Strings.postCommentDeleteFailed,
            undo = {
                val restored = deletingComments.remove(comment.id)?.comment ?: return@change
                discussions[postID] = comments(postID).with(restored, at) { it.id }
                reconcileComments(postID, comment.id)
            },
        ) { login ->
            discussing.withLock {
                ask { login.deleteComment(postID, comment.id) }
                if (this.login !== login) return@withLock
                deletingComments.remove(comment.id)
                try {
                    post(postID)?.let { loadComments(login, it) }
                } catch (failure: SpaceException.SignedOut) {
                    throw failure
                } catch (_: SpaceException) {}
            }
        }
    }

    fun reactToComment(postID: Long, commentID: String, emoji: String) {
        if (commentID in sendingComments || commentID in deletingComments) return
        val target = post(postID)?.takeIf { it.readable } ?: return
        val comment = comments(postID).firstOrNull { it.id == commentID } ?: return
        val previous = comment.reactions.firstOrNull { it.mine }?.emoji
        val next = if (previous == emoji) null else emoji
        showCommentReaction(postID, commentID, next)
        val existing = commentReactions[commentID]
        if (existing != null) {
            existing.emoji = next
            return
        }
        commentReactions[commentID] = WantedReaction(emoji = next, settled = previous)
        var settled = previous
        change(
            Strings.reactionFailed,
            undo = {
                commentReactions.remove(commentID)
                showCommentReaction(postID, commentID, settled)
                reconcileComments(postID, commentID)
            },
        ) { login ->
            while (true) {
                val pending = commentReactions[commentID] ?: break
                if (pending.emoji == settled) break
                val sent = discussing.withLock {
                    val current = commentReactions[commentID] ?: return@withLock null
                    if (current.emoji == settled) return@withLock null
                    val targetEmoji = current.emoji
                    ask { login.reactToComment(target.author.id, postID, commentID, targetEmoji) }
                    if (this.login !== login) return@withLock null
                    WantedReaction(targetEmoji)
                }
                if (sent == null) break
                settled = sent.emoji
                commentReactions[commentID]?.settled = settled
                deletingComments[commentID]?.let { deleted ->
                    deleted.comment =
                        deleted.comment.copy(
                            reactions = withOwnReaction(deleted.comment.reactions, settled)
                        )
                }
            }
            if (this.login !== login) return@change
            commentReactions.remove(commentID)
            if (commentID !in deletingComments) {
                discussing.withLock {
                    if (this.login !== login) return@withLock
                    try {
                        post(postID)?.let { loadComments(login, it) }
                    } catch (failure: SpaceException.SignedOut) {
                        throw failure
                    } catch (_: SpaceException) {}
                }
            }
        }
    }

    fun removeCommentReaction(postID: Long, commentID: String, actorID: String) {
        if (commentID in sendingComments || commentID in deletingComments) return
        if (actorID == me.id) {
            val own =
                comments(postID)
                    .firstOrNull { it.id == commentID }
                    ?.reactions
                    ?.firstOrNull { it.mine } ?: return
            reactToComment(postID, commentID, own.emoji)
            return
        }
        val target = post(postID)?.takeIf { it.author.id == me.id } ?: return
        val comment = comments(postID).firstOrNull { it.id == commentID } ?: return
        val index = comment.reactions.indexOfFirst { it.actor.id == actorID }
        if (index < 0) return
        val removedReaction = comment.reactions[index]
        val key = commentID to actorID
        if (removingCommentReactions.putIfAbsent(key, removedReaction) != null) return
        discussions[postID] =
            comments(postID).map { item ->
                if (item.id == commentID) {
                    item.copy(reactions = item.reactions.filterNot { it.actor.id == actorID })
                } else item
            }
        change(
            Strings.postCommentReactionRemoveFailed,
            undo = {
                removingCommentReactions.remove(key)
                discussions[postID] =
                    comments(postID).map { item ->
                        if (
                            item.id == commentID && item.reactions.none { it.actor.id == actorID }
                        ) {
                            val updated = item.reactions.toMutableList()
                            updated.add(index.coerceAtMost(updated.size), removedReaction)
                            item.copy(reactions = updated)
                        } else item
                    }
                reconcileComments(postID, commentID)
            },
        ) { login ->
            discussing.withLock {
                if (key !in removingCommentReactions || commentID in deletingComments) {
                    return@withLock
                }
                ask { login.removeCommentReaction(target.id, commentID, actorID) }
                if (this.login !== login) return@withLock
                removingCommentReactions.remove(key)
                deletingComments[commentID]?.let { deleted ->
                    deleted.comment =
                        deleted.comment.copy(
                            reactions =
                                deleted.comment.reactions.filterNot { it.actor.id == actorID }
                        )
                }
                if (commentID !in deletingComments) {
                    try {
                        post(postID)?.let { loadComments(login, it) }
                    } catch (failure: SpaceException.SignedOut) {
                        throw failure
                    } catch (_: SpaceException) {}
                }
            }
        }
    }

    fun messages(friendID: String): List<Message> = conversations[friendID].orEmpty()

    fun messageKey(message: Message): String = messageKeys[message.id] ?: message.id

    fun messagesLoad(friendID: String): Load = conversationLoads[friendID] ?: Load.Loading

    suspend fun loadMessages(friendID: String): Boolean {
        val current = login ?: return false
        if (friends.none { it.person.id == friendID }) return false
        if (messagesLoad(friendID) == Load.Failed) conversationLoads[friendID] = Load.Loading
        return try {
            chatting.withLock {
                val page = ask { current.messages(friendID, before = null) }
                if (this.login !== current || friends.none { it.person.id == friendID }) {
                    return false
                }
                val shown = messages(friendID)
                val loaded =
                    page.messages.map {
                        val wanted = reactions[it.id]
                        if (wanted != null) it.copy(reaction = wanted.emoji) else it
                    }
                val start = shown.indexOfFirst { it.id == loaded.firstOrNull()?.id }
                if (start <= 0) showEarlier(friendID, page.earlier)
                conversations[friendID] =
                    shown.take(start.coerceAtLeast(0)) +
                        loaded +
                        shown.filter { it.id.startsWith(LocalID) }
            }
            conversationLoads[friendID] = Load.Ready
            true
        } catch (_: SpaceException) {
            if (messagesLoad(friendID) == Load.Loading) conversationLoads[friendID] = Load.Failed
            false
        }
    }

    fun earlierLoad(friendID: String): Load? =
        if (friendID in earlier) earlierLoads[friendID] ?: Load.Loading else null

    fun earlierPage(friendID: String): String? = earlier[friendID]

    suspend fun loadEarlier(friendID: String) {
        val current = login ?: return
        if (friends.none { it.person.id == friendID }) return
        earlierLoads.remove(friendID)
        try {
            chatting.withLock {
                val before = earlier[friendID] ?: return
                val page = ask { current.messages(friendID, before) }
                if (this.login !== current || friends.none { it.person.id == friendID }) return
                val loaded =
                    page.messages.map {
                        val wanted = reactions[it.id]
                        if (wanted != null) it.copy(reaction = wanted.emoji) else it
                    }
                conversations[friendID] = loaded + messages(friendID)
                showEarlier(friendID, page.earlier)
            }
        } catch (_: SpaceException) {
            earlierLoads[friendID] = Load.Failed
        }
    }

    private fun showEarlier(friendID: String, before: String?) {
        if (before == null) earlier.remove(friendID) else earlier[friendID] = before
    }

    fun send(friendID: String, text: String, quote: Quote?, onFailed: () -> Unit = {}) {
        val target = friends.firstOrNull { it.person.id == friendID }?.person
        if (text.isBlank() || target == null) return
        val quoted = quote?.let { post(it.post)?.takeIf(Post::isShowable) }
        if (quote != null && quoted?.author?.id != friendID) return
        val localID = newID()
        val nowMs = System.currentTimeMillis()
        val trimmed = text.trim()
        val local =
            Message(localID, mine = true, trimmed, quote, reaction = null, createdAtMs = nowMs)
        conversations[friendID] = messages(friendID) + local
        change(
            Strings.chatSendFailed,
            friend = target,
            undo = {
                conversations[friendID] = messages(friendID).filterNot { it.id == localID }
                if (quote != null) giveBack(PostDraft.Reply(quote.post), trimmed)
                onFailed()
            },
        ) { login ->
            chatting.withLock {
                val sent =
                    if (quoted == null) ask { login.sendMessage(friendID, trimmed) }
                    else ask { login.replyToPost(friendID, quoted.id, quote.picture, trimmed) }
                messageKeys[sent.id] = localID
                conversations[friendID] =
                    messages(friendID).map { if (it.id == localID) sent else it }
                friends = friends.map {
                    if (it.person.id == friendID) {
                        it.copy(
                            last =
                                LastMessage(
                                    trimmed,
                                    mine = true,
                                    reaction = null,
                                    sent.createdAtMs,
                                )
                        )
                    } else it
                }
            }
        }
    }

    fun toggleHeart(friendID: String, messageID: String) {
        val message = messages(friendID).firstOrNull { it.id == messageID } ?: return
        if (message.mine) return
        reactToMessage(friendID, messageID, message.reaction ?: "❤️")
    }

    fun reactToMessage(friendID: String, messageID: String, emoji: String) {
        val message = messages(friendID).firstOrNull { it.id == messageID } ?: return
        if (message.mine) return
        val person = friends.firstOrNull { it.person.id == friendID }?.person
        val previous = message.reaction
        val next = if (previous == emoji) null else emoji
        if (next != null && !isValidEmoji(next)) return
        showReaction(friendID, messageID, next)
        val existing = reactions[messageID]
        if (existing != null) {
            existing.emoji = next
            return
        }
        reactions[messageID] = WantedReaction(emoji = next, settled = previous)
        var settled = previous
        change(
            Strings.reactionFailed,
            friend = person,
            undo = {
                reactions.remove(messageID)
                showReaction(friendID, messageID, settled)
                quietly { _ -> loadMessages(friendID) }
                quietly(::loadPeople)
            },
        ) { login ->
            while (true) {
                val pending = reactions[messageID] ?: break
                if (pending.emoji == settled) break
                val sent = chatting.withLock {
                    val current = reactions[messageID] ?: return@withLock null
                    if (current.emoji == settled) return@withLock null
                    val targetEmoji = current.emoji
                    ask { login.react(friendID, messageID, targetEmoji) }
                    if (this.login !== login) return@withLock null
                    WantedReaction(targetEmoji)
                }
                if (sent == null) break
                settled = sent.emoji
                reactions[messageID]?.settled = settled
            }
            if (this.login !== login) return@change
            reactions.remove(messageID)
            quietly(::loadPeople)
        }
    }

    fun poke(friendID: String) {
        val target = friends.firstOrNull { it.person.id == friendID }?.person ?: return
        change(Strings.commonPokeFailed(target.displayName), target, undo = {}) { login ->
            ask { login.poke(friendID) }
        }
    }

    fun markRead(friendID: String) {
        val wasUnread = friends.any { it.person.id == friendID && it.unread }
        val version = ++peopleLoads
        friends = friends.map { if (it.person.id == friendID) it.copy(unread = false) else it }
        quietly { current ->
            try {
                ask { current.markRead(friendID) }
            } catch (failure: SpaceException) {
                if (wasUnread && peopleLoads == version) {
                    friends = friends.map {
                        if (it.person.id == friendID) it.copy(unread = true) else it
                    }
                }
                throw failure
            }
            loadPeople(current)
        }
    }

    suspend fun addFriend(username: String): Boolean {
        val current = login ?: throw SpaceException.SignedOut()
        val adding =
            checkNotNull(scope).async { ask { current.addFriend(username) }.also { reload() } }
        return adding.await() == FriendState.REQUESTED
    }

    fun accept(request: FriendRequest) {
        val at = requests.indexOf(request)
        if (at < 0) return
        ++peopleLoads
        arrange(friends = friends + Friend(request.person, unread = false, last = null))
        change(
            Strings.friendsAcceptFailed,
            friend = request.person,
            undo = {
                arrange(
                    friends = friends.filterNot { it.person.id == request.person.id },
                    requests = requests.with(request, at) { it.person.id },
                )
            },
        ) { login ->
            ask { login.acceptRequest(request.id) }
            reload()
        }
    }

    fun decline(request: FriendRequest) {
        removeRequest(
            request,
            Strings.friendsDeclineFailed,
            get = { requests },
            set = { requests = it },
        )
    }

    fun cancelRequest(request: FriendRequest) {
        removeRequest(request, Strings.friendsCancelFailed, get = { sent }, set = { sent = it })
    }

    private fun removeRequest(
        request: FriendRequest,
        failed: String,
        get: () -> List<FriendRequest>,
        set: (List<FriendRequest>) -> Unit,
    ) {
        val at = get().indexOf(request)
        if (at < 0) return
        ++peopleLoads
        set(get() - request)
        change(
            failed,
            undo = {
                set(get().with(request, at) { it.person.id })
                arrange()
            },
        ) { login ->
            ask { login.removeRequest(request.id) }
            quietly(::loadPeople)
        }
    }

    fun unfriend(friendID: String) {
        val at = friends.indexOfFirst { it.person.id == friendID }
        val entry = friends.getOrNull(at) ?: return
        ++peopleLoads
        friends = friends - entry
        change(
            Strings.chatRemoveFailed(entry.person.displayName),
            undo = { arrange(friends = friends.with(entry, at) { it.person.id }) },
        ) { login ->
            ask { login.unfriend(friendID) }
            forget(friendID)
            account?.evictPictures()
            reload()
        }
    }

    internal fun pick(photo: NewPhoto): String = "picked/${++nextID}".also { picks[it] = photo }

    internal fun rekeyPick(id: String): String? {
        val current = picks.remove(id) ?: return null
        return pick(current.copy(video = null))
    }

    internal fun repick(id: String, photo: NewPhoto) {
        picks[id] = photo
        account?.evictPicture(id)
    }

    internal fun dropPicks(ids: Collection<String>) {
        picks -= ids
    }

    fun publish(images: List<String>, caption: String, request: String): Deferred<Boolean> {
        val current = login ?: return CompletableDeferred(false)
        val photos = images.map(picks::getValue)
        return checkNotNull(scope).async { publish(current, photos, caption.trim(), request) }
    }

    fun removePost(postID: Long) {
        val target = post(postID)?.takeIf { it.author.id == me.id } ?: return
        val at = posts.indexOf(target)
        posts = posts - target
        own.posts = own.posts.filterNot { it.id == postID }
        visited.remove(postID)
        removed += postID
        change(
            Strings.postRemoveFailed,
            undo = {
                removed -= postID
                own.posts += target
                if (at < 0) visited[postID] = target
                else posts = posts.with(target, at) { it.id.toString() }
                if (postID in discussions) reconcileComments(postID)
            },
        ) { login ->
            discussing.withLock {
                ask { login.deletePost(postID) }
                if (this.login !== login) return@withLock
                val commentIDs = buildSet {
                    discussions.remove(postID)?.forEach { add(it.id) }
                    deletingComments.entries
                        .filter { it.value.postID == postID }
                        .forEach { add(it.key) }
                }
                for (id in commentIDs) {
                    commentReactions.remove(id)
                    removingCommentReactions.keys.removeAll { it.first == id }
                    deletingComments.remove(id)
                }
                discussionLoads.remove(postID)
                unsent.remove(PostDraft.Comment(postID))
                unsent.remove(PostDraft.Reply(postID))
            }
            if (this.login !== login) return@change
            target.photos.forEach { account?.evictPicture(it.picture) }
            reloadPosts()
        }
    }

    fun previewPost(ids: Set<String>): Post? {
        val selected = confirmed(ids)
        return wall.firstPage.firstOrNull { it.author.id in selected && it.isShowable }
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
            else -> openingWidget = quietly {
                    try {
                        findPost(tap.authorID, tap.postID)
                        deepLinkPost = tap
                    } catch (failure: SpaceException.SignedOut) {
                        throw failure
                    } catch (_: SpaceException) {
                        notice = Notice(Strings.commonError)
                    }
                }
        }
    }

    private fun ready() {
        opening = Load.Ready
        widgetTap?.invoke()
        widgetTap = null
    }

    private fun activeLogin(): SpaceLogin = login ?: throw SpaceException.Failed()

    private suspend fun <T> ask(call: suspend () -> T): T =
        (account ?: throw SpaceException.SignedOut()).ask(call)

    private fun quietly(work: suspend (SpaceLogin) -> Unit): Job? {
        val current = login ?: return null
        return scope?.launch {
            try {
                work(current)
            } catch (_: SpaceException) {}
        }
    }

    private fun change(
        failed: String,
        friend: Person? = null,
        undo: () -> Unit,
        call: suspend (SpaceLogin) -> Unit,
    ) = quietly { current ->
        try {
            call(current)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException.FriendNotReady) {
            if (login !== current) return@quietly
            undo()
            notice = friend?.let { Notice(Strings.friendsNotReady(it.username)) } ?: Notice(failed)
        } catch (_: SpaceException) {
            if (login !== current) return@quietly
            undo()
            notice = Notice(failed)
        }
    }

    private suspend fun load(current: SpaceLogin) = coroutineScope {
        launch { loadPeople(current) }
        if (ownOpened) launch { loadOwnPosts(current) }
        loadFeed(current)
    }

    private fun reload() {
        wall.startOver()
        quietly(::load)
    }

    private suspend fun loadPeople(current: SpaceLogin) {
        val load = ++peopleLoads
        val people = ask { current.people() }
        if (load == peopleLoads) show(people)
    }

    private suspend fun loadFeed(current: SpaceLogin) {
        if (wall.load { cursor -> ask { current.feed(cursor) } }) refreshes += 1
    }

    private suspend fun loadOwnPosts(current: SpaceLogin) {
        if (ownPostsLoad == Load.Failed) ownPostsLoad = Load.Loading
        try {
            if (!ownOpened) {
                ownOpened = true
                ask { current.cachedOwnPosts() }?.let { own.show(Feed(it, next = null)) }
            }
            if (own.load { cursor -> ask { current.ownPosts(cursor) } }) ownPostsLoad = Load.Ready
        } catch (failure: SpaceException) {
            if (ownPostsLoad == Load.Loading) ownPostsLoad = Load.Failed
            throw failure
        }
    }

    private fun reloadPosts() {
        quietly(::loadFeed)
        if (ownOpened) quietly(::loadOwnPosts)
    }

    private fun arrange(
        friends: List<Friend> = this.friends,
        requests: List<FriendRequest> = this.requests,
        sent: List<FriendRequest> = this.sent,
    ) {
        val known = friends.mapTo(HashSet()) { it.person.id }
        this.friends = friends
        this.requests = requests.filter { known.add(it.person.id) }
        this.sent = sent.filter { known.add(it.person.id) }
    }

    private fun show(people: People) {
        val removedFriends = friends.any { old ->
            people.friends.none { it.person.id == old.person.id }
        }
        arrange(people.friends, people.requests, people.sent)
        val allowed = people.friends.mapTo(HashSet()) { it.person.id }.apply { add(me.id) }
        wall.posts = wall.posts.filter { it.author.id in allowed }
        visited.values.removeAll { it.author.id !in allowed }
        if (removedFriends) account?.evictPictures()
        account?.syncPushContacts(people.friends)
    }

    private fun noteThumbs(post: Post) {
        for (photo in post.photos) {
            photo.thumbHash?.let { thumbHashes[photo.picture] = it }
        }
    }

    private fun settled(list: List<Post>): List<Post> =
        list.filterNot { it.id in removed }.map(::settled)

    private fun settled(post: Post): Post {
        noteThumbs(post)
        return post.copy(
            liked = likes[post.id] ?: post.liked,
            fresh = post.fresh || post.id in justPosted,
        )
    }

    private fun showReaction(friendID: String, messageID: String, reaction: String?) {
        val list = conversations[friendID] ?: return
        conversations[friendID] = list.map {
            if (it.id == messageID) it.copy(reaction = reaction) else it
        }
    }

    private fun withOwnReaction(
        current: List<CommentReaction>,
        emoji: String?,
    ): List<CommentReaction> {
        val others = current.filterNot { it.mine }
        return if (emoji == null) others else others + CommentReaction(me, emoji, mine = true)
    }

    private fun showCommentReaction(postID: Long, commentID: String, emoji: String?) {
        discussions[postID] =
            comments(postID).map { comment ->
                if (comment.id == commentID) {
                    comment.copy(reactions = withOwnReaction(comment.reactions, emoji))
                } else comment
            }
    }

    private fun confirmedComment(comment: Comment): Comment {
        var reactions = comment.reactions
        commentReactions[comment.id]?.let { pending ->
            reactions = withOwnReaction(reactions, pending.settled)
        }
        for ((key, removed) in removingCommentReactions) {
            if (key.first == comment.id && reactions.none { it.actor.id == key.second }) {
                reactions = reactions + removed
            }
        }
        return comment.copy(reactions = reactions)
    }

    private fun settledComment(comment: Comment): Comment {
        val wanted = commentReactions[comment.id]
        val filtered =
            comment.reactions.filterNot { (comment.id to it.actor.id) in removingCommentReactions }
        return comment.copy(
            reactions = if (wanted != null) withOwnReaction(filtered, wanted.emoji) else filtered
        )
    }

    private fun showLike(postID: Long, liked: Boolean) {
        fun update(post: Post) =
            if (post.id != postID || post.liked == liked) post
            else post.copy(liked = liked, likes = post.likes + if (liked) 1 else -1)
        posts = posts.map(::update)
        visited[postID]?.let { visited[postID] = update(it) }
    }

    private fun reconcileComments(postID: Long, commentID: String? = null) {
        if (commentID != null && commentID in deletingComments) return
        quietly { current ->
            discussing.withLock {
                if (
                    this.login !== current ||
                        postID in removed ||
                        (commentID != null && commentID in deletingComments)
                ) {
                    return@withLock
                }
                val target = post(postID) ?: return@withLock
                try {
                    loadComments(current, target)
                } catch (failure: SpaceException.SignedOut) {
                    throw failure
                } catch (_: SpaceException) {}
            }
        }
    }

    private suspend fun loadComments(current: SpaceLogin, target: Post): List<Comment> {
        if (commentsLoad(target.id) == Load.Failed) discussionLoads[target.id] = Load.Loading
        try {
            val fetched = ask { current.comments(target.author.id, target.id) }
            if (this.login !== current || target.id in removed) return emptyList()
            val loaded = fetched.filterNot { it.id in deletingComments }.map(::settledComment)
            val loadedIDs = loaded.mapTo(HashSet()) { it.id }
            discussions[target.id] =
                loaded +
                    comments(target.id).filter { it.id in sendingComments && it.id !in loadedIDs }
            discussionLoads[target.id] = Load.Ready
            return loaded
        } catch (failure: SpaceException) {
            if (commentsLoad(target.id) == Load.Loading) discussionLoads[target.id] = Load.Failed
            throw failure
        }
    }

    private suspend fun addComment(
        current: SpaceLogin,
        target: Post,
        placeholder: Comment,
    ): Comment? =
        try {
            ask {
                current.addComment(target.author.id, target.id, placeholder.id, placeholder.text)
            }
            placeholder.copy(canDelete = true)
        } catch (failure: SpaceException.SignedOut) {
            throw failure
        } catch (_: SpaceException) {
            null
        }

    private suspend fun publish(
        current: SpaceLogin,
        photos: List<NewPhoto>,
        caption: String,
        request: String,
    ): Boolean =
        try {
            val created = ask { current.publish(photos, caption, request) }
            justPosted += created.id
            for (pages in listOf(wall, own)) {
                pages.posts =
                    listOf(settled(created)) + pages.posts.filterNot { it.id == created.id }
            }
            reloadPosts()
            true
        } catch (_: SpaceException.SignedOut) {
            false
        } catch (_: SpaceException.PostLimit) {
            notice = Notice(Strings.composePostLimit)
            false
        } catch (_: SpaceException) {
            notice = Notice(Strings.composeFailed)
            false
        }

    private fun forget(friendID: String) {
        posts = posts.filterNot { it.author.id == friendID }
        visited.values.removeAll { it.author.id == friendID }
        conversations.remove(friendID)?.forEach { reactions.remove(it.id) }
        conversationLoads.remove(friendID)
        earlier.remove(friendID)
        earlierLoads.remove(friendID)
    }

    private fun confirmed(ids: Set<String>) = ids.intersect(friends.map { it.person.id }) - me.id

    private fun newID() = "$LocalID${++nextID}"
}

private fun <T> List<T>.with(item: T, at: Int, id: (T) -> String): List<T> {
    val rest = filterNot { id(it) == id(item) }
    return rest.take(at) + item + rest.drop(at)
}
