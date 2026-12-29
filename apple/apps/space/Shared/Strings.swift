enum Strings {
    static let you = "You"
    static let cancel = "Cancel"
    static let close = "Close"
    static let continueLabel = "Continue"
    static let copy = "Copy"
    static let delete = "Delete"
    static let done = "Done"
    static let edit = "Edit"
    static let more = "More"
    static let remove = "Remove"
    static let save = "Save"
    static let saved = "Saved"
    static let tryAgain = "Try again"
    static let video = "Video"
    static let like = "Like"
    static let unlike = "Unlike"
    static let post = "Post"
    static let posting = "Posting"
    static let home = "Home"
    static let friends = "Friends"
    static let logIn = "Log in"
    static let logOut = "Log out"
    static let keep = "Keep"
    static let keepEditing = "Keep editing"
    static let discard = "Discard"
    static let accept = "Accept"
    static let notNow = "Not now"
    static let poke = "Poke"
    static let waiting = "Waiting"
    static let comment = "Comment"
    static let privateReply = "Private reply"
    static let play = "Play"
    static let trim = "Trim"
    static let cover = "Cover"
    static let chosen = "Chosen"
    static let notChosen = "Not chosen"
    static let usernamePlaceholder = "username"

    static let ageNow = "now"
    static func ageMinutes(_ minutes: Int) -> String { "\(minutes)m" }
    static func ageHours(_ hours: Int) -> String { "\(hours)h" }
    static func ageDays(_ days: Int) -> String { "\(days)d" }
    static let justNow = "just now"
    static func minutesAgo(_ count: Int) -> String {
        count == 1 ? "1 minute ago" : "\(count) minutes ago"
    }
    static func hoursAgo(_ count: Int) -> String {
        count == 1 ? "1 hour ago" : "\(count) hours ago"
    }
    static func daysAgo(_ count: Int) -> String {
        count == 1 ? "1 day ago" : "\(count) days ago"
    }

    static let welcomeTitle = "More social, less media."
    static let welcomeSubtitle = "Everyday photos for your friends and family."
    static let createSpace = "Create your Space"
    static let settingThingsUp = "Setting things up"
    static let loggingOut = "Logging out"
    static let signInAgain = "Sign in again"
    static func signInAgainNote(_ email: String) -> String {
        "Your sign-in ended. Sign in as \(email) to pick up where you left off."
    }
    static let thatDidntWork = "That didn't work"
    static let openingYourSpace = "Opening your space"
    static let couldntReachSpace = "Couldn't reach your space."
    static let newPost = "New post"
    static func yourPostFrom(_ age: String) -> String { "Your post from \(age)" }
    static let friendsOnHomeScreen = "Friends on your Home Screen"
    static let chooseWhosePhotos = "Choose whose photos appear there"
    static let logOutTitle = "Log out of Space?"
    static let logOutBody = "This signs you out of Space on the web and on your other devices too."

    static let offlineShowingSaved = "You're offline. Showing what was saved."
    static func friendNotReady(_ username: String) -> String {
        "Ask @\(username) to open Space, then try again."
    }
    static let couldntLoadVideo = "Couldn't load the video."
    static let couldntSaveLike = "Couldn't save your like."
    static let couldntDeletePost = "Couldn't delete the post."
    static let couldntPostComment = "Couldn't post your comment."
    static let couldntDeleteComment = "Couldn't delete the comment."
    static let couldntSendMessage = "Couldn't send your message."
    static let couldntSaveHeart = "Couldn't save your heart."
    static func couldntPoke(_ name: String) -> String { "Couldn't poke \(name)." }
    static let couldntAcceptRequest = "Couldn't accept the request."
    static let couldntDeclineRequest = "Couldn't decline the request."
    static let couldntCancelRequest = "Couldn't cancel the request."
    static func couldntRemoveFriend(_ name: String) -> String { "Couldn't remove \(name)." }
    static let postNoLongerAvailable = "That post is no longer available"
    static func youPoked(_ name: String) -> String { "You poked \(name)" }

    static let yourPosts = "Your posts"
    static func postsBy(_ name: String) -> String { "Posts by \(name)" }
    static let nothingNewSinceLastLooked = "Nothing new since you last looked"
    static func newSinceLastLooked(_ count: Int) -> String {
        "\(count) new since you last looked"
    }
    static let allCaughtUp = "You're all caught up"
    static let posted = "Posted."
    static func postedToFriends(_ count: Int) -> String {
        count == 1 ? "Posted to your friend" : "Posted to your \(count) friends"
    }
    static let noPhotosHereYet = "No photos here yet."
    static let showEveryone = "Show everyone"
    static let noPhotosYet = "No photos yet."
    static let emptyHomeHint = "Post one, or add a friend to see theirs."
    static let postAPhoto = "Post a photo"
    static let addAFriend = "Add a friend"
    static let couldntLoadEarlierPosts = "Couldn't load earlier posts."
    static let loadEarlier = "Load earlier"
    static let thatsEverything = "That's everything."
    static func commentsCount(_ count: Int) -> String {
        count == 1 ? "1 comment" : "\(count) comments"
    }
    static let postUnavailable = "This post is unavailable"
    static func postUnavailableBy(_ author: String) -> String {
        "\(author) removed it or changed who can see it."
    }

    static func photoPosition(_ index: Int, of count: Int) -> String {
        "Photo \(index) of \(count)"
    }
    static func likesCount(_ count: Int) -> String {
        count == 1 ? "1 like" : "\(count) likes"
    }
    static let postCommentAction = "Post comment"
    static let sendPrivatelyAction = "Send privately"

    static let yourPeopleGatherHere = "Your people gather here"
    static func friendsCount(_ count: Int) -> String {
        count == 1 ? "1 friend" : "\(count) friends"
    }
    static func friendsSummary(friends: Int, unread: Int) -> String {
        let news = unread == 1 ? "1 has something new." : "\(unread) have something new."
        return "\(friendsCount(friends)). \(news)"
    }
    static let holdFaceToPoke = "Hold a face to poke"
    static let wantsToBeFriends = "Wants to be friends"
    static let requestHint = "You'll see their name and photos once you accept."
    static func latestPhotoFrom(_ name: String, age: String) -> String {
        "Latest photo from \(name), \(age)"
    }
    static let friendsNow = "You are friends now"
    static let newActivity = "New activity"
    static func youLoved(_ text: String) -> String { "You loved \"\(text)\"" }
    static func loved(_ text: String) -> String { "Loved \"\(text)\"" }
    static func youSaid(_ text: String) -> String { "You: \(text)" }
    static let noFriendsYet = "No friends here yet"
    static let noFriendsHint =
        "Space is for people you know. When one of them asks, they show up here."
    static let onYourHomeScreen = "On your Home Screen"
    static let nobodyYetChooseFriends = "Nobody yet. Choose friends."

    static let askForUsername = "Ask for their Space username."
    static let sendRequest = "Send request"
    static func friendsCanAddYouAs(_ username: String) -> String {
        "Friends can add you as @\(username)"
    }
    static let usernameCopied = "Username copied"
    static let thatsYou = "That's you."
    static func requestSentTo(_ username: String) -> String { "Request sent to @\(username)" }
    static func youAndUsernameAreFriends(_ username: String) -> String {
        "You and @\(username) are friends now"
    }
    static let noOneHasUsername = "No one has that username."
    static let friendLimitReached = "You've reached the friend limit."

    static let conversationGone = "This conversation is no longer here."
    static let couldntLoadMessages = "Couldn't load messages."
    static func pokeFriend(_ name: String) -> String { "Poke \(name)" }
    static let removeFriend = "Remove friend"
    static func removeFriendTitle(_ name: String) -> String { "Remove \(name)?" }
    static let removeFriendBody = "You'll stop seeing each other's photos and this chat."
    static func onlyYouAndCanRead(_ name: String) -> String {
        "Only you and \(name) can read this"
    }
    static func messageFriend(_ name: String) -> String { "Message \(name)" }
    static let quotedPhoto = "Quoted photo"
    static let removeHeart = "Remove heart"
    static let leaveHeart = "Leave a heart"

    static let removePostTitle = "Remove this post?"
    static let removeForEveryone = "Remove for everyone"
    static let removePost = "Remove post"
    static let turnSoundOn = "Turn sound on"
    static let turnSoundOff = "Turn sound off"
    static let aShortVideo = "A short video."
    static let noCaption = "No caption."
    static let couldntLoadComments = "Couldn't load comments."
    static let noCommentsYet = "No comments yet."
    static let addAComment = "Add a comment"
    static func replyPrivatelyTo(_ name: String) -> String { "Reply to \(name) privately" }
    static func sentPrivatelyTo(_ name: String) -> String { "Sent privately to \(name)" }
    static func youRepliedPrivatelyTo(_ name: String) -> String {
        "You replied privately to \(name)"
    }
    static let postRemoved = "Post removed"

    static let discardPostTitle = "Discard this post?"
    static let discardPostBody = "What you picked and your words will be gone."
    static let pickPhotoOrVideo = "Pick a photo or a video below"
    static func removeItem(_ index: Int) -> String { "Remove item \(index)" }
    static func itemOf(_ index: Int, count: Int) -> String { "\(index) of \(count)" }
    static let moveEarlier = "Move earlier"
    static let moveLater = "Move later"
    static func pickUpTo(_ limit: Int) -> String { "Pick up to \(limit) photos and videos." }
    static let addAnotherCarousel = "Add another and it becomes a carousel."
    static let captionPlaceholder = "Say something, or don't"
    static let caption = "Caption"
    static let choosePhotosOrVideos = "Choose photos or videos"
    static let addMore = "Add more"
    static let postLimitReached =
        "You've reached the 250-post limit. Delete a post to share another."
    static let couldntPost = "Couldn't post. Your photos are still here."
    static let photoUnreadable = "That photo wouldn't open. Try another."
    static let videoUnreadable = "That video wouldn't open. Try another."
    static let videoTooLarge = "This video is too large. Try a shorter trim."
    static let couldntPrepareVideo = "Couldn't prepare the video."
    static let yourClip = "Your clip"
    static func clipLengthOfLimit(_ length: String) -> String { "\(length) of up to 20 seconds" }
    static let coverHint = "The picture friends see before it plays."

    static let friendsAddYouWithThis = "Friends add you with this."
    static let checking = "Checking…"
    static let couldntCheck = "Couldn't check."
    static func usernameFree(_ username: String) -> String { "@\(username) is free." }
    static func usernameTaken(_ username: String) -> String { "@\(username) is taken." }
    static let usernameTooShort = "At least 4 characters."
    static let usernameTooLong = "30 characters at most."
    static let usernameCharacters = "Start with a letter or a number."
    static let usernameReserved = "Usernames can't start with ente."
    static let setUpYourSpace = "Set up your Space"
    static let setupProfileHint =
        "Friends see your name and photo. Anyone can look up your username."
    static let editProfile = "Edit profile"
    static let cropHint = "Drag to move. Pinch to zoom."
    static let changePicture = "Change picture"
    static let addPicture = "Add picture"
    static let yourName = "Your name"
    static let yourPicture = "Your picture"

    static let homeScreen = "Home Screen"
    static let chooseFriends = "Choose friends"
    static let nothingNewYet = "Nothing new yet"
    static let openSpaceToRefresh = "Open Space to refresh"
    static let whoAppears = "Who appears"
    static let onlyConfirmedFriends = "Only confirmed friends. They won't be notified."
    static let addFriendForWidget = "Add a friend first to show their photos on your Home Screen."
    static let widgetAddHint =
        "To add the widget, press and hold the Space icon on your Home Screen and pick a size."
    static let widgetVisibleHint = "Anyone who can see your Home Screen can see these photos."
    static let widgetRemovedHint =
        "After you remove a friend, iOS may keep showing their last photo for a while."
    static let widgetSelectionSaved = "Widget selection saved"
    static let widgetNoFriendsUnsaved = "No friends, not saved yet."
    static func friendsNotSaved(_ count: Int) -> String {
        count == 1 ? "1 friend, not saved yet." : "\(count) friends, not saved yet."
    }
    static let chooseFriendsForWidget = "Choose friends to fill this widget."
    static func selectedFriends(_ names: String) -> String { "Selected \(names)." }
    static let nextPicture = "Next picture"
    static let widgetDescription = "See the latest photo from friends you choose in Space."
    static func widgetSpokenPhoto(
        name: String, username: String, age: String, page: Int, count: Int
    ) -> String {
        let base = "\(name), \(username), photo, \(age)"
        return count > 1 ? "\(base), picture \(page) of \(count)" : base
    }
}
