package io.ente.space

internal object Strings {
    const val appName = "Space"
    const val commonBack = "Back"
    const val commonLiked = "Liked"

    fun commonLikes(count: Int) = if (count == 1) "1 like" else "$count likes"

    fun commonMessage(name: String) = "Message $name"

    const val commonNewPost = "New post"
    const val commonNotLiked = "Not liked"
    const val commonOpenPost = "Open the post"

    fun commonPhotoPosition(index: Int, count: Int) = "Photo $index of $count"

    const val commonPoke = "Poke"

    fun commonPokeFailed(name: String) = "Couldn't poke $name."

    const val commonPostGone = "That post is no longer available"
    const val commonQuotedPhoto = "Quoted photo"
    const val commonRemove = "Remove"
    const val commonSend = "Send"
    const val commonTryAgain = "Try again"
    const val commonVideo = "Video"
    const val commonYou = "You"

    fun commonYouPoked(name: String) = "You poked $name"

    const val ageNow = "now"

    fun ageMinutes(minutes: Int) = "${minutes}m"

    fun ageHours(hours: Int) = "${hours}h"

    fun ageDays(days: Int) = "${days}d"

    const val navFriends = "Friends"
    const val navWall = "Wall"
    const val wallCaughtUp = "You're all caught up"
    const val wallEmpty = "No photos yet."
    const val wallEmptyPost = "Post a photo"

    fun wallFresh(count: Int) = "$count new"

    const val wallGone = "Post unavailable"

    fun wallGoneBy(author: String, age: String) = "$author, $age"

    const val wallLikeFailed = "Couldn't save your like."
    const val wallMore = "Show earlier posts"
    const val wallMoreFailed = "Couldn't load earlier posts."

    const val wallNoneHere = "No photos here yet."
    const val wallOffline = "You're offline. Showing what was saved."

    fun wallOnlyPerson(name: String) = "Posts by $name"

    const val wallOnlyYou = "Your posts"
    const val wallOwnFailed = "Couldn't load your posts."
    const val wallShowEveryone = "Show everyone"
    const val wallWidgets = "Friends on your home screen"
    const val postAddComment = "Add a comment"

    fun postAgo(age: String) = "$age ago"

    const val postComment = "Comment"
    const val postCommentActions = "Comment actions"
    const val postCommentDelete = "Delete"
    const val postCommentDeleteFailed = "Couldn't delete the comment."
    const val postCommentFailed = "Couldn't post your comment."

    fun postCommentReact(emoji: String) = "React with $emoji"

    fun postCommentReactionCount(emoji: String, count: Int) =
        if (count == 1) "$emoji, 1 reaction" else "$emoji, $count reactions"

    const val moreReactions = "More reactions"
    const val reactionFailed = "Couldn't save your reaction."
    const val reactionUnsupported = "That emoji isn't supported yet."
    const val postCommentReactionRemoveFailed = "Couldn't remove the reaction."
    const val postCommentReactions = "Reactions"

    fun postCommentRemoveOwnReaction(emoji: String) = "Remove $emoji reaction"

    fun postCommentRemoveReaction(name: String) = "Remove $name's reaction"

    const val postCommentsFailed = "Couldn't load comments."
    const val postJustNow = "Just now"
    const val postMore = "More"
    const val postNoComments = "No comments yet."

    fun postPhotoBy(index: Int, count: Int, author: String) = "Photo $index of $count by $author"

    const val postPrivateReply = "Private reply"
    const val postRemoveBody = "This removes it for everyone."
    const val postRemoveFailed = "Couldn't delete the post."
    const val postRemoveMenu = "Remove post"
    const val postRemoveTitle = "Remove this post?"
    const val postRemoved = "Post removed"

    fun postReplied(name: String) = "You replied privately to $name"

    fun postReplyTo(name: String) = "Reply to $name privately"

    fun postSent(name: String) = "Sent privately to $name"

    const val postVideoFailed = "Couldn't load the video."
    const val postVideoMute = "Turn sound off"
    const val postVideoPlay = "Play video"
    const val postVideoSoundOff = "Sound off"
    const val postVideoSoundOn = "Sound on"
    const val postVideoUnmute = "Turn sound on"
    const val friendsAccept = "Accept"
    const val friendsAcceptFailed = "Couldn't accept the request."
    const val friendsCancel = "Cancel"
    const val friendsCancelFailed = "Couldn't cancel the request."

    fun friendsCount(count: Int) = if (count == 1) "1 friend" else "$count friends"

    const val friendsDecline = "Not now"
    const val friendsDeclineFailed = "Couldn't decline the request."
    const val friendsEmpty = "No friends yet"

    fun friendsLatestPhoto(name: String) = "Latest photo from $name"

    fun friendsLoved(text: String) = "Loved “$text”"

    fun friendsReacted(emoji: String, text: String) = "Reacted $emoji to “$text”"

    const val friendsNewActivity = "New activity"

    fun friendsNotReady(username: String) = "Ask @$username to open Space, then try again."

    const val friendsOpenChat = "Open chat"
    const val friendsRequest = "Wants to be friends"
    const val friendsSayHello = "Say hello"
    const val friendsSent = "Waiting"

    fun friendsSummary(people: String, news: String) = "$people. $news"

    const val friendsTitle = "Friends"
    const val friendsUnread = "Unread"

    fun friendsWaiting(count: Int) =
        if (count == 1) "1 has something new." else "$count have something new."

    const val friendsWelcome = "You are friends now"
    const val friendsWidget = "On your home screen"
    const val friendsWidgetChoose = "Choose friends for your home screen"

    fun friendsYouLoved(text: String) = "You loved “$text”"

    fun friendsYouReacted(emoji: String, text: String) = "You reacted $emoji to “$text”"

    fun friendsYouSaid(text: String) = "You: $text"

    const val addFriend = "Add a friend"
    const val addFriendCopied = "Username copied"
    const val addFriendCopy = "Copy"

    fun addFriendDone(username: String) = "You and @$username are friends now"

    const val addFriendLimit = "You've reached the friend limit."

    fun addFriendMe(username: String) = "Friends can add you as @$username"

    const val addFriendSelf = "That's you."
    const val addFriendSend = "Send request"

    fun addFriendSent(username: String) = "Request sent to @$username"

    const val addFriendUnknown = "No one has that username."
    const val chatGone = "This conversation is no longer available."
    const val chatHeart = "Heart"
    const val chatHearted = "Hearted"
    const val chatLoadFailed = "Couldn't load messages."
    const val chatReact = "React"

    fun chatReacted(emoji: String) = "Reacted $emoji"

    fun chatPoke(name: String) = "Poke $name"

    const val chatRemove = "Remove friend"
    const val chatRemoveBody = "You'll stop seeing each other's photos and this chat."

    fun chatRemoveFailed(name: String) = "Couldn't remove $name."

    fun chatRemoveTitle(name: String) = "Remove $name?"

    fun chatSaid(name: String, text: String) = "$name: $text"

    const val chatSendFailed = "Couldn't send your message."
    const val composeAddMore = "Add more"
    const val composeCaptionHint = "Caption"
    const val composeChoose = "Choose photos and videos"

    fun composeClipFailed(index: Int) = "Couldn't prepare video $index"

    fun composeClipPreparing(index: Int) = "Preparing video $index"

    const val composeClose = "Close"

    fun composeCount(selected: Int, limit: Int) = "$selected of $limit"

    const val composeDiscard = "Discard"
    const val composeDiscardBody = "This draft will be lost."
    const val composeDiscardTitle = "Discard this post?"
    const val composeFailed = "Couldn't post."
    const val composeLimit = "Up to ten per post"
    const val composeMoveEarlier = "Move this one earlier"
    const val composeMoveLater = "Move this one later"

    fun composePhotoInPost(index: Int, count: Int) = "Photo $index of $count in the post"

    const val composePick = "Pick up to ten photos and videos"
    const val composePost = "Post"
    const val composePostLimit =
        "You've reached the 250-post limit. Delete a post to share another."
    const val composePosting = "Posting"
    const val composeTakeOut = "Take this one out"

    fun composeVideoPosition(index: Int, count: Int) = "Video $index of $count"

    const val clipCancel = "Cancel"
    const val clipCover = "Cover"
    const val clipDone = "Done"
    const val clipEdit = "Edit the video"
    const val clipEnd = "End of the clip"
    const val clipFailed = "Couldn't prepare the video."

    fun clipInPost(place: Int, count: Int, seconds: Int) =
        "Video $place of $count in the post, ${clipSeconds(seconds)}"

    const val clipLimit = "Up to 20 seconds"
    const val clipPlace = "Place of the clip"
    const val clipPreparing = "Preparing"

    fun clipSeconds(seconds: Int) = if (seconds == 1) "1 second" else "$seconds seconds"

    const val clipStart = "Start of the clip"
    const val clipTitle = "Trim the video"
    const val clipTooLarge = "This video is too large. Try a shorter trim."
    const val clipUnreadable = "That video wouldn't open. Try another."
    const val widgetSelect = "Choose friends"
    const val widgetExpired = "Open Space to refresh"
    const val widgetEmpty = "Nothing new yet"

    fun widgetPhoto(name: String, username: String, age: String) =
        "Open the post by $name, @$username, $age"

    const val widgetAdd = "Add to home screen"
    const val widgetCannotPin = "This launcher cannot pin widgets. Add Space from the widgets list."

    const val widgetNoFriends = "Add a friend first."

    fun widgetPicture(label: String, place: Int, count: Int) = "$label, picture $place of $count"

    fun widgetPlace(age: String, place: Int, count: Int) = "$age · $place of $count"

    fun widgetPreview(label: String) = "Widget preview. $label"

    const val widgetSave = "Save"
    const val widgetSaved = "Saved"

    const val widgetTitle = "Home screen"
    const val widgetWho = "Who appears"
    const val onboardingWelcomeTitle = "More social, less media."
    const val onboardingWelcomePhotos = "Everyday photos for your friends and family."
    const val onboardingSignUp = "Create your Space"
    const val onboardingSignIn = "Log in"
    const val onboardingDone = "Looks good"
    const val onboardingSaving = "Setting up…"
    const val profileTitle = "Your profile"
    const val profileNameHint = "Your name"
    const val profileUsernameHint = "username"
    const val profileUsernameEmpty = "Friends add you with this."
    const val profileUsernameChecking = "Checking…"

    fun profileUsernameFree(username: String) = "@$username is free."

    fun profileUsernameTaken(username: String) = "@$username is taken."

    const val profileUsernameShort = "At least 4 characters."
    const val profileUsernameLong = "30 characters at most."
    const val profileUsernameCharacters = "Start with a letter or a number."

    fun profileUsernameReserved(username: String) = "@$username is reserved."

    const val profileUsernameUnchecked = "Couldn't check. Tap to try again."
    const val profilePictureAdd = "Add picture"
    const val profilePictureChange = "Change picture"
    const val profilePictureRemove = "Remove picture"
    const val profilePictureUnreadable = "That photo wouldn't open. Try another."
    const val profilePictureCrop = "Your picture"
    const val profileSave = "Save"
    const val profileSaving = "Saving…"
    const val profileLoading = "Getting your profile…"
    const val profileLogOut = "Log out"
    const val profileLogOutTitle = "Log out of Space?"
    const val profileLogOutBody = "This also logs you out on the web and your other devices."
    const val openingTitle = "Opening your space"
    const val openingFailed = "Couldn't reach your space."
    const val setupTitle = "Setting up your Space"
    const val setupFailed = "That didn't work"
    const val signInAgainTitle = "Sign in again"

    fun signInAgainNote(email: String) = "Sign in as $email to continue."

    const val commonError = "Something went wrong. Please try again."
    const val pushTitle = "Ente Space"
    const val pushGenericBody = "New activity"
    const val pushSomeone = "Someone"
    const val pushChannelMessages = "Messages and pokes"
    const val pushChannelPosts = "Posts and comments"
    const val pushChannelFriends = "Friend requests"
    const val pushToggleTitle = "Notifications"
    const val pushToggleDenied = "Turn on in Settings"
    const val pushPostOffline = "Couldn't open this post while offline."

    fun pushPostCreated(who: String) = "$who shared a new post"

    fun pushPostLiked(who: String) = "$who liked your post"

    fun pushCommentOnYourPost(who: String) = "$who commented on your post"

    fun pushCommentOnPost(who: String) = "$who commented on a post"

    fun pushCommentReply(who: String) = "$who replied to your comment"

    fun pushCommentReaction(who: String) = "$who reacted to your comment"

    fun pushMessageSent(who: String) = "$who sent you a message"

    fun pushPostReplied(who: String) = "$who replied to your post"

    fun pushMessageLiked(who: String) = "$who reacted to your message"

    fun pushPokeSent(who: String) = "$who poked you"

    fun pushPokePrompt(who: String) = "$who poked you. Tap to post"

    fun pushFriendRequested(who: String) = "$who wants to be friends"

    fun pushFriendAdded(who: String) = "$who accepted your friend request"
}
