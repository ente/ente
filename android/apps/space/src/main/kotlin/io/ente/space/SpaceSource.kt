package io.ente.space

import io.ente.space.bindings.FriendState
import io.ente.space.bindings.NewPhoto
import io.ente.space.bindings.Placeholder

internal class SpaceFeed(val posts: List<SpacePost>, val next: String?)

internal class SpaceThread(val messages: List<SpaceMessage>, val earlier: String?)

// Request ids are keyed by the other person, whether they asked or were asked.
internal class SpacePeople(
    val friends: List<SpacePerson>,
    val unreadIDs: Set<String>,
    val latest: Map<String, SpaceMessage>,
    val requests: List<SpacePerson>,
    val sent: List<SpacePerson>,
    val requestIDs: Map<String, Long>,
)

// Where a signed-in person's content comes from. Every call can throw SpaceException.
internal interface SpaceSource {
    suspend fun savedFeed(): List<SpacePost>?

    suspend fun feed(cursor: String?): SpaceFeed

    suspend fun savedOwnPosts(): List<SpacePost>?

    suspend fun ownPosts(cursor: String?): SpaceFeed

    suspend fun post(authorID: String, postID: String): SpacePost

    suspend fun markFeedSeen()

    suspend fun like(post: SpacePost, like: Boolean)

    suspend fun publish(photos: List<NewPhoto>, caption: String, request: String): SpacePost

    suspend fun deletePost(postID: String)

    suspend fun picture(id: String): ByteArray

    // Null for a picture that came without one.
    fun placeholder(id: String): Placeholder?

    suspend fun saveVideo(picture: String, path: String)

    suspend fun comments(post: SpacePost): List<SpaceComment>

    suspend fun addComment(post: SpacePost, id: String, text: String)

    suspend fun deleteComment(postID: String, commentID: String)

    suspend fun savedPeople(): SpacePeople?

    suspend fun people(): SpacePeople

    suspend fun addFriend(username: String): FriendState

    suspend fun acceptRequest(requestID: Long)

    suspend fun removeRequest(requestID: Long)

    suspend fun unfriend(friendID: String)

    suspend fun markRead(friendID: String)

    suspend fun poke(friendID: String)

    suspend fun messages(friend: SpacePerson, before: String?): SpaceThread

    suspend fun love(messageID: String, love: Boolean)

    suspend fun send(friend: SpacePerson, text: String): SpaceMessage

    suspend fun reply(post: SpacePost, picture: String?, text: String): SpaceMessage
}
