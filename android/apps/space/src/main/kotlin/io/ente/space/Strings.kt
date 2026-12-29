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
    const val wallEmptyHint = "Post one, or add a friend to see theirs."
    const val wallEmptyPost = "Post a photo"

    fun wallFresh(count: Int) = "$count new since you last looked"

    const val wallGone = "Post unavailable"

    fun wallGoneBy(author: String, age: String) = "$author, $age"

    const val wallLikeFailed = "Couldn't save your like."
    const val wallMore = "Show earlier posts"
    const val wallMoreFailed = "Couldn't load earlier posts."

    fun wallNoneFrom(name: String) = "Nothing from $name on the wall"

    const val wallNoneFromYou = "Nothing from you on the wall"
    const val wallNoneHere = "Nothing here"
    const val wallNothingNew = "Nothing new since you last looked"
    const val wallOffline = "You're offline. Showing what was saved."

    fun wallOnlyPerson(name: String) = "Only $name. Tap the face again for everyone."

    const val wallOnlyYou = "Only you. Tap your face again for everyone."
    const val wallOwnFailed = "Couldn't load your posts."
    const val wallShowEveryone = "Show everyone"
    const val wallWidgets = "Friends on your home screen"
    const val postAddComment = "Add a comment"

    fun postAgo(age: String) = "$age ago"

    const val postComment = "Comment"
    const val postCommentDelete = "Delete"
    const val postCommentDeleteFailed = "Couldn't delete the comment."
    const val postCommentFailed = "Couldn't post your comment."
    const val postCommentsFailed = "Couldn't load comments."
    const val postJustNow = "Just now"
    const val postMore = "More"
    const val postNoComments = "No comments yet."
    const val postNoCommentsFirst = "No comments yet. Yours could be the first."

    fun postPhotoBy(index: Int, count: Int, author: String) = "Photo $index of $count by $author"

    const val postPrivateReply = "Private reply"
    const val postRemoveBody = "It disappears for your friends too, along with its comments."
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
    const val friendsEmpty = "Nobody here yet"
    const val friendsEmptyHint = "When you and someone else accept each other, they show up here."

    fun friendsLatestPhoto(name: String) = "Latest photo from $name"

    fun friendsLoved(text: String) = "Loved “$text”"

    const val friendsNewActivity = "New activity"
    const val friendsNoneYet = "Your people gather here"

    fun friendsNotReady(username: String) = "Ask @$username to open Space, then try again."

    const val friendsOpenChat = "Open chat"
    const val friendsPokeHint = "Hold a face to poke"
    const val friendsRequest = "Wants to be friends"
    const val friendsRequestHint = "You'll see their name and photos once you accept."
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
    const val friendsWidgetNobody = "Nobody yet. Choose friends."

    fun friendsYouLoved(text: String) = "You loved “$text”"

    fun friendsYouSaid(text: String) = "You: $text"

    const val addFriend = "Add a friend"
    const val addFriendCopied = "Username copied"
    const val addFriendCopy = "Copy"

    fun addFriendDone(username: String) = "You and @$username are friends now"

    const val addFriendHint = "Ask for their Space username."
    const val addFriendLimit = "You've reached the friend limit."

    fun addFriendMe(username: String) = "Friends can add you as @$username"

    const val addFriendSelf = "That's you."
    const val addFriendSend = "Send request"

    fun addFriendSent(username: String) = "Request sent to @$username"

    const val addFriendUnknown = "No one has that username."
    const val chatGone = "This conversation is no longer available."
    const val chatHeart = "Heart"
    const val chatHeartFailed = "Couldn't save your heart."
    const val chatHearted = "Hearted"
    const val chatLoadFailed = "Couldn't load messages."

    fun chatPoke(name: String) = "Poke $name"

    fun chatPrivate(name: String) = "Only you and $name can read this"

    const val chatRemove = "Remove friend"
    const val chatRemoveBody = "You'll stop seeing each other's photos and this chat."

    fun chatRemoveFailed(name: String) = "Couldn't remove $name."

    const val chatRemoveHeart = "Remove heart"

    fun chatRemoveTitle(name: String) = "Remove $name?"

    fun chatSaid(name: String, text: String) = "$name: $text"

    const val chatSayHello = "Say hello. Nobody else will see it."
    const val chatSendFailed = "Couldn't send your message."
    const val composeAddMore = "Add more"
    const val composeCaptionHint = "Say something, or don't"
    const val composeChoose = "Choose photos and videos"

    fun composeClipFailed(index: Int) = "Couldn't prepare video $index"

    fun composeClipPreparing(index: Int) = "Preparing video $index"

    const val composeClose = "Close"

    fun composeCount(selected: Int, limit: Int) = "$selected of $limit"

    const val composeDiscard = "Discard"
    const val composeDiscardBody = "What you picked and your words will be gone."
    const val composeDiscardTitle = "Discard this post?"
    const val composeEmpty = "Your post starts here"
    const val composeEmptyHint = "Pick a photo or a video below"
    const val composeFailed = "Couldn't post. Your photos are still here."
    const val composeLimit = "Ten is the most a post can hold"
    const val composeMoveEarlier = "Move this one earlier"
    const val composeMoveLater = "Move this one later"
    const val composeOnePhoto = "One photo so far"
    const val composeOneVideo = "One video so far"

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
    const val widgetName = "Friends on Space"
    const val widgetDescription = "The latest photo from friends you choose in Space."
    const val widgetSelect = "Choose friends"
    const val widgetExpired = "Open Space to refresh"
    const val widgetEmpty = "Nothing new yet"

    fun widgetPhoto(name: String, username: String, age: String) =
        "Open the post by $name, @$username, $age"

    const val widgetAdd = "Add to home screen"
    const val widgetCannotPin = "This launcher cannot pin widgets. Add Space from the widgets list."

    fun widgetNames(first: String, second: String) = "$first and $second"

    const val widgetNoFriends = "Friends you add in Space will show up here."
    const val widgetNoteRemoved =
        "After you remove a friend, your launcher may keep showing their last picture for a while."
    const val widgetNoteSeen =
        "Photos on your home screen can be seen by anyone who can see your unlocked phone."

    fun widgetPicture(label: String, place: Int, count: Int) = "$label, picture $place of $count"

    fun widgetPlace(age: String, place: Int, count: Int) = "$age · $place of $count"

    fun widgetPreview(label: String) = "Widget preview. $label"

    const val widgetSave = "Save"
    const val widgetSaved = "Saved"
    const val widgetStatusNone = "Choose friends to fill this widget."
    const val widgetStatusSaved = "Widget selection saved."

    fun widgetStatusSelected(names: String) = "Selected $names."

    fun widgetStatusUnsaved(count: Int) =
        if (count == 1) "1 friend, not saved yet." else "$count friends, not saved yet."

    const val widgetStatusUnsavedNone = "No friends, not saved yet."
    const val widgetTitle = "Home screen"
    const val widgetWho = "Whose photos appear"
    const val widgetWhoDetail = "Only confirmed friends. They won’t be notified."
    const val onboardingWelcomeTitle = "More social, less media."
    const val onboardingWelcomePhotos = "Everyday photos for your friends and family."
    const val onboardingSignUp = "Create your Space"
    const val onboardingSignIn = "Log in"
    const val onboardingUsernameNote = "This one is public. It is how a friend finds you."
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
    const val profilePictureHint = "Drag to move. Pinch to zoom."
    const val profilePictureUnreadable = "That photo wouldn't open. Try another."
    const val profilePictureCrop = "Your picture"
    const val profileSave = "Save"
    const val profileSaving = "Saving…"
    const val profileLoading = "Getting your profile…"
    const val profileLogOut = "Log out"
    const val profileLogOutTitle = "Log out of Space?"
    const val profileLogOutBody =
        "This signs you out of Space on the web and on your other devices too."
    const val openingTitle = "Opening your space"
    const val openingFailed = "Couldn't reach your space."
    const val setupTitle = "Setting up your Space"
    const val setupNote = "This only takes a moment."
    const val setupFailed = "That didn't work"
    const val signInAgainTitle = "Sign in again"

    fun signInAgainNote(email: String) =
        "Space needs you to sign in as $email again. Everything on this phone stays."

    const val commonError = "Something went wrong. Please try again."
}
