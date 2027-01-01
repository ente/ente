package io.ente.photos.lab

import io.ente.photos.lab.gallery.MediaKind
import java.text.NumberFormat

internal object Strings {
    const val ente = "Ente"

    const val back = "Back"
    const val close = "Close"
    const val continueLabel = "Continue"
    const val retry = "Retry"
    const val tryAgain = "Try again"
    const val verify = "Verify"
    const val goBack = "Go back"
    const val startAgain = "Start again"

    const val accounts = "Accounts"
    const val addAccount = "Add account"
    const val chooseAccount = "Choose an account"

    fun moreOptions(email: String) = "More options for $email"

    fun signedInAs(email: String) = "Signed in as $email"

    fun switchTo(email: String) = "Switch to $email"

    fun logInAgainAs(email: String) = "Log in again as $email"

    const val settings = "Settings"
    const val appearance = "Appearance"
    const val systemTheme = "System"
    const val lightTheme = "Light"
    const val darkTheme = "Dark"
    const val activeSessions = "Active sessions"
    const val thisDevice = "This device"

    fun lastActive(date: String) = "Last active $date"

    const val sessionExpired = "Session expired"
    const val logInAgain = "Log in again"
    const val logout = "Log out"
    const val remove = "Remove"

    fun removeDamagedLogin(email: String) =
        "The saved login for $email is damaged. Remove it from this device?"

    fun logOutOf(email: String) = "Log out of $email?"

    const val removeLoginDescription = "This removes the saved login from this device."
    const val revocationFailed = "Signed out locally. Check active sessions on another device."

    const val loginToEnte = "Login to Ente"
    const val logInLabel = "Log in"
    const val signUp = "Sign up"
    const val alreadyHaveAnAccount = "Already have an account?"
    const val dontHaveAnAccount = "Don't have an account?"
    const val emailHint = "Enter your email address"
    const val enterYourPasswordHint = "Enter your password"
    const val createAccountTitle = "Create an account"
    const val createAccount = "Create account"
    const val createPassword = "Create password"

    fun minimumPasswordLength(length: Int) = "Use at least $length characters."

    const val verifyEmail = "Verify email"
    const val verificationCode = "Verification code"
    const val codeResent = "Code resent!"
    const val twoFactorAuthTitle = "Two-factor authentication"
    const val enterCodeHint = "Enter the 6-digit code from your authenticator app"
    const val verifyWithPasskey = "Verify with passkey"
    const val passkeyInstructions = "Complete verification in your browser, then return here."
    const val checkStatus = "Check status"

    const val recoveryKey = "Recovery key"
    const val recoveryKeyOnForgotPassword =
        "If you forget your password, the only way you can recover your data is with this key."
    const val savedRecoveryKeyQuestion = "Have you saved your recovery key?"
    const val confirmSavedRecoveryKey = "I have saved my recovery key"
    const val showRecoveryKey = "Show recovery key"
    const val shareRecoveryKey = "Share recovery key"
    const val recoveryKeyUnavailable = "Could not show recovery key"

    const val finishSignup = "Finish creating your account"
    const val resumeSignup = "Resume signup"
    const val logInInstead = "Log in instead"
    const val discardSignup = "Discard signup"

    fun discardSignupFor(email: String) = "Discard saved signup for $email?"

    const val discardSignupDescription =
        "This clears the saved setup on this device. It does not delete the account."
    const val saveAccount = "Save account"
    const val retrySaving = "Retry saving"
    const val retrySavingDescription = "We couldn't finish saving your account. Please try again."

    const val savedAccountsDamaged = "Couldn’t open saved accounts on this device."

    const val askTitle = "See the photos on this phone"
    const val askMessage = "They stay on this device."
    const val accessOffTitle = "Photo access is off"
    const val accessOffMessage = "Turn it on in Settings to see the photos on this phone."
    const val openSettings = "Open settings"
    const val nothingSelectedTitle = "No photos selected"
    const val nothingSelectedMessage = "Choose which photos to show here."
    const val selectPhotos = "Select photos"
    const val noPhotosTitle = "No photos yet"
    const val noPhotosMessage = "Photos you take or save on this phone show up here."
    const val showingSelected = "Showing selected photos"
    const val manage = "Manage"
    const val selectMore = "Select more photos"
    const val allowAll = "Allow all photos"
    const val galleryFailed = "Couldn't refresh your photos"
    const val finding = "Finding your photos"

    fun indexing(count: Int) = "Indexing ${number(count)}"

    const val photosTab = "Photos"
    const val albumsTab = "Albums"
    const val mediaTypes = "Media types"
    const val phoneStorage = "Phone storage"
    const val today = "Today"
    const val yesterday = "Yesterday"
    const val thisWeek = "This week"
    const val lastWeek = "Last week"

    const val viewOptions = "View options"
    const val layout = "Layout"
    const val originalShapes = "Original shapes"
    const val squares = "Squares"
    const val groupBy = "Group by"
    const val groupDay = "Day"
    const val groupWeek = "Week"
    const val groupMonth = "Month"
    const val groupYear = "Year"
    const val zoom = "Zoom"
    const val zoomIn = "Zoom in"
    const val zoomOut = "Zoom out"

    fun columnsCount(count: Int) = "$count columns"

    fun items(count: Int) = if (count == 1) "1 item" else "${number(count)} items"

    fun mediaKind(kind: MediaKind) =
        when (kind) {
            MediaKind.FAVORITE -> "Favorites"
            MediaKind.VIDEO -> "Videos"
            MediaKind.SLOW_MOTION -> "Slow motion"
            MediaKind.SCREENSHOT -> "Screenshots"
            MediaKind.ANIMATED -> "Animated"
            MediaKind.RAW -> "RAW"
        }

    const val photo = "Photo"
    const val video = "Video"
    const val slowMotionVideo = "Slow motion video"
    const val gif = "GIF"
    const val raw = "RAW"
    const val rawPhoto = "RAW photo"
    const val favorite = "Favorite"

    const val viewer = "Photo viewer"
    const val share = "Share"
    const val addToFavorites = "Add to favorites"
    const val removeFromFavorites = "Remove from favorites"
    const val moveToTrash = "Move to trash"
    const val couldNotChange = "Couldn't change this photo. Please try again."
    const val couldNotOpen = "Couldn't open this photo"
    const val couldNotPlay = "Couldn't play this video"
    const val audioUnavailable = "Audio is in use by another app"
    const val play = "Play"
    const val pause = "Pause"
    const val position = "Position"

    const val details = "Details"
    const val date = "Date"
    const val time = "Time"
    const val name = "Name"
    const val dimensions = "Dimensions"
    const val duration = "Duration"
    const val folder = "Folder"
    const val type = "Type"

    fun pixels(width: Int, height: Int) = "$width × $height"

    private fun number(count: Int): String = NumberFormat.getIntegerInstance().format(count)
}
