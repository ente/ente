package io.ente.space

import io.ente.space.bindings.Comment
import io.ente.space.bindings.Feed
import io.ente.space.bindings.FriendState
import io.ente.space.bindings.LastMessage
import io.ente.space.bindings.Message
import io.ente.space.bindings.NewPhoto
import io.ente.space.bindings.People
import io.ente.space.bindings.Person
import io.ente.space.bindings.Post
import io.ente.space.bindings.SpaceLogin
import io.ente.space.bindings.placeholder as decodePlaceholder

internal class LiveSpace(
    private val account: SpaceAccount,
    private val login: SpaceLogin,
    private val me: () -> SpacePerson,
) : SpaceSource {
    private val thumbHashes = mutableMapOf<String, String>()

    override suspend fun savedFeed() = account.ask { login.cachedFeed() }?.map(::post)

    override suspend fun feed(cursor: String?) = feed(account.ask { login.feed(cursor) })

    override suspend fun savedOwnPosts() = account.ask { login.cachedOwnPosts() }?.map(::post)

    override suspend fun ownPosts(cursor: String?) = feed(account.ask { login.ownPosts(cursor) })

    override suspend fun post(authorID: String, postID: String) =
        post(account.ask { login.post(authorID, postID.toLong()) })

    override suspend fun markFeedSeen() = account.ask { login.markFeedSeen() }

    override suspend fun like(post: SpacePost, like: Boolean) {
        account.ask { login.like(post.author.id, post.id.toLong(), like) }
    }

    override suspend fun publish(photos: List<NewPhoto>, caption: String, request: String) =
        post(account.ask { login.publish(photos, caption, request) })

    override suspend fun deletePost(postID: String) = account.ask {
        login.deletePost(postID.toLong())
    }

    override suspend fun picture(id: String) = account.ask { login.picture(id) }

    override fun placeholder(id: String) = thumbHashes[id]?.let(::decodePlaceholder)

    override suspend fun saveVideo(picture: String, path: String) = account.ask {
        login.saveVideo(picture, path)
    }

    override suspend fun comments(post: SpacePost) =
        account.ask { login.comments(post.author.id, post.id.toLong()) }.map(::comment)

    override suspend fun addComment(post: SpacePost, id: String, text: String) = account.ask {
        login.addComment(post.author.id, post.id.toLong(), id, text)
    }

    override suspend fun deleteComment(postID: String, commentID: String) = account.ask {
        login.deleteComment(postID.toLong(), commentID)
    }

    override suspend fun savedPeople() = account.ask { login.cachedPeople() }?.let(::people)

    override suspend fun people() = people(account.ask { login.people() })

    override suspend fun addFriend(username: String): FriendState = account.ask {
        login.addFriend(username)
    }

    override suspend fun acceptRequest(requestID: Long) = account.ask {
        login.acceptRequest(requestID)
    }

    override suspend fun removeRequest(requestID: Long) = account.ask {
        login.removeRequest(requestID)
    }

    override suspend fun unfriend(friendID: String) = account.ask { login.unfriend(friendID) }

    override suspend fun markRead(friendID: String) = account.ask { login.markRead(friendID) }

    override suspend fun poke(friendID: String) = account.ask { login.poke(friendID) }

    override suspend fun messages(friend: SpacePerson, before: String?): SpaceThread {
        val thread = account.ask { login.messages(friend.id, before) }
        return SpaceThread(thread.messages.map { message(it, friend) }, thread.earlier)
    }

    override suspend fun love(messageID: String, love: Boolean) = account.ask {
        login.love(messageID, love)
    }

    override suspend fun send(friend: SpacePerson, text: String) =
        message(account.ask { login.sendMessage(friend.id, text) }, friend)

    override suspend fun reply(post: SpacePost, picture: String?, text: String) =
        message(
            account.ask { login.replyToPost(post.author.id, post.id.toLong(), picture, text) },
            post.author,
        )

    private fun person(person: Person) =
        SpacePerson(
            person.id,
            person.name ?: "@${person.username}",
            person.username,
            person.picture.orEmpty(),
        )

    private fun feed(feed: Feed) = SpaceFeed(feed.posts.map(::post), feed.next)

    private fun post(post: Post): SpacePost {
        for (photo in post.photos) photo.thumbHash?.let { thumbHashes[photo.picture] = it }
        val first = post.photos.firstOrNull()
        val width = first?.width ?: 0
        val height = first?.height ?: 0
        return SpacePost(
            id = post.id.toString(),
            author = person(post.author),
            images = post.photos.map { it.picture },
            caption = post.caption.orEmpty(),
            createdAtMs = post.createdAtMs,
            liked = post.liked,
            likes = post.likes.toInt(),
            isNew = post.fresh,
            isVideo = post.photos.any { it.video },
            unavailable = !post.readable,
            aspect = if (width > 0 && height > 0) width.toFloat() / height else null,
            videos = post.photos.filter { it.video }.mapTo(mutableSetOf()) { it.picture },
        )
    }

    private fun comment(comment: Comment) =
        SpaceComment(
            comment.id,
            person(comment.author),
            comment.text,
            canDelete = comment.canDelete,
        )

    private fun message(message: Message, friend: SpacePerson) =
        SpaceMessage(
            message.id,
            if (message.mine) me() else friend,
            message.text,
            message.quote?.let { SpaceQuote(it.post.toString(), index = 0, it.picture) },
            loved = message.loved,
        )

    private fun people(people: People) =
        SpacePeople(
            friends = people.friends.map { person(it.person) },
            unreadIDs = people.friends.filter { it.unread }.mapTo(mutableSetOf()) { it.person.id },
            latest =
                people.friends
                    .mapNotNull { friend -> friend.last?.let { latest(it, person(friend.person)) } }
                    .toMap(),
            requests = people.requests.map { person(it.person) },
            sent = people.sent.map { person(it.person) },
            requestIDs = (people.requests + people.sent).associate { it.person.id to it.id },
        )

    private fun latest(last: LastMessage, friend: SpacePerson): Pair<String, SpaceMessage>? {
        val text = last.text ?: return null
        // A heart is always on the other person's message.
        val author = if (last.mine != last.heart) me() else friend
        return friend.id to SpaceMessage("latest", author, text, quote = null, loved = last.heart)
    }
}
