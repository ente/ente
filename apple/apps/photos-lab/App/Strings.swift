import CoreGraphics
import Foundation

enum Strings {
    static let ente = "Ente"

    static let back = "Back"
    static let close = "Close"
    static let cancel = "Cancel"
    static let continueLabel = "Continue"
    static let ok = "OK"
    static let retry = "Retry"
    static let tryAgain = "Try again"
    static let verify = "Verify"
    static let goBack = "Go back"
    static let startAgain = "Start again"

    static let accounts = "Accounts"
    static let addAccount = "Add account"
    static let chooseAccount = "Choose an account"
    static func moreOptions(_ email: String) -> String { "More options for \(email)" }
    static func switchTo(_ email: String) -> String { "Switch to \(email)" }
    static func logInAgainAs(_ email: String) -> String { "Log in again as \(email)" }

    static let openSettings = "Open Settings"
    static let askTitle = "See the photos on this iPhone"
    static let askMessage = "Browse your library without uploading it to Ente."
    static let accessOffTitle = "Photo access is off"
    static let accessOffMessage = "Turn it on in Settings to see the photos on this iPhone."
    static let restrictedMessage = "Photo access is restricted on this iPhone."
    static let nothingSelectedTitle = "No photos selected"
    static let noPhotosTitle = "No photos yet"
    static let noPhotosMessage = "Photos you take or save on this iPhone show up here."
    static let galleryFailedTitle = "Couldn't load your photos"
    static let galleryFailedMessage = "Please try again."
    static func finding(_ count: Int) -> String {
        "Finding your photos · \(count.formatted())"
    }
    static let showingSelected = "Showing selected photos"
    static let manage = "Manage"
    static let selectMore = "Select more photos"
    static let allowAll = "Allow all photos"

    static let photosTab = "Photos"
    static let collections = "Collections"
    static let noCollections = "Your albums and favorites will appear here."
    static let mediaTypes = "Media types"
    static let more = "More"
    static let select = "Select"
    static let selectPhotos = "Select photos"
    static func selected(_ count: Int) -> String { "\(count) selected" }
    static let originalShapes = "Original shapes"
    static let squares = "Squares"
    static let zoomIn = "Zoom in"
    static let zoomOut = "Zoom out"
    static let favorite = "Favorite"
    static let unfavorite = "Remove from favorites"
    static let share = "Share"
    static let delete = "Delete"
    static let play = "Play"
    static let pause = "Pause"
    static let position = "Position"
    static let couldNotShare = "Couldn't get this ready to share"
    static let couldNotChange = "Couldn't change this photo"
    static let couldNotDelete = "Couldn't delete this photo"
    static let couldNotLoadVideo = "Couldn't load video"
    static let couldNotLoadLivePhoto = "Couldn't load Live Photo"
    static let couldNotLoadAnimation = "Couldn't load animation"

    static let details = "Details"
    static let gif = "GIF"
    static let type = "Type"
    static let dimensions = "Dimensions"
    static let duration = "Duration"
    static func dimensions(_ size: CGSize) -> String {
        "\(Int(size.width)) × \(Int(size.height))"
    }
    static func type(_ photo: Photo) -> String {
        switch photo.media {
        case .video: "Video"
        case .livePhoto: "Live Photo"
        default: photo.mark == .animated ? "Animated image" : "Photo"
        }
    }
    static func photo(_ photo: Photo) -> String {
        [
            photo.isFavorite ? "Favorite" : nil, type(photo), photo.duration?.clock,
            photo.date.formatted(date: .abbreviated, time: .shortened),
        ].compactMap { $0 }.joined(separator: ", ")
    }
    static func photos(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count.formatted()) items"
    }

    private static func relativeDay(_ date: Date) -> String? {
        Calendar.current.isDateInToday(date)
            ? "Today"
            : Calendar.current.isDateInYesterday(date) ? "Yesterday" : nil
    }
    static func downloading(_ fraction: Double) -> String {
        "Downloading from iCloud \(Int(fraction * 100))%"
    }
    static func day(_ date: Date) -> String {
        let thisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return relativeDay(date)
            ?? date.formatted(
                thisYear
                    ? .dateTime.day().month(.wide) : .dateTime.day().month(.abbreviated).year())
    }
    static func shortDay(_ date: Date) -> String {
        relativeDay(date) ?? date.formatted(.dateTime.weekday(.abbreviated).day())
    }

    static func mediaKind(_ kind: MediaKind) -> String {
        switch kind {
        case .favorite: "Favorites"
        case .video: "Videos"
        case .livePhoto: "Live Photos"
        case .portrait: "Portrait"
        case .panorama: "Panoramas"
        case .slowMotion: "Slo-mo"
        case .timeLapse: "Time-lapse"
        case .cinematic: "Cinematic"
        case .burst: "Bursts"
        case .screenshot: "Screenshots"
        case .screenRecording: "Screen recordings"
        case .animated: "Animated"
        }
    }

    static let appearance = "Appearance"
    static let systemTheme = "System"
    static let lightTheme = "Light"
    static let darkTheme = "Dark"
    static let activeSessions = "Active sessions"
    static let thisDevice = "This device"
    static func lastActive(_ date: String) -> String { "Last active \(date)" }
    static let sessionExpired = "Session expired"
    static let logInAgain = "Log in again"
    static let logout = "Log out"
    static let remove = "Remove"
    static func removeDamagedLogin(_ email: String) -> String {
        "The saved login for \(email) is damaged. Remove it from this device?"
    }
    static func logOutOf(_ email: String) -> String { "Log out of \(email)?" }
    static let revocationFailed = "Signed out locally. Check active sessions on another device."

    static let loginToEnte = "Login to Ente"
    static let logInLabel = "Log in"
    static let signUp = "Sign up"
    static let alreadyHaveAnAccount = "Already have an account?"
    static let dontHaveAnAccount = "Don't have an account?"
    static let emailHint = "Enter your email address"
    static let enterYourPasswordHint = "Enter your password"
    static let createAccountTitle = "Create an account"
    static let createAccount = "Create account"
    static let createPassword = "Create password"
    static func minimumPasswordLength(_ length: Int) -> String {
        "Use at least \(length) characters."
    }

    static let verifyEmail = "Verify email"
    static let verificationCode = "Verification code"
    static let codeResent = "Code resent!"
    static let twoFactorAuthTitle = "Two-factor authentication"
    static let enterCodeHint = "Enter the 6-digit code from your authenticator app"
    static let verifyWithPasskey = "Verify with passkey"
    static let passkeyInstructions = "Complete verification in your browser, then return here."
    static let checkStatus = "Check status"

    static let recoveryKey = "Recovery key"
    static let recoveryKeyOnForgotPassword =
        "If you forget your password, the only way you can recover your data is with this key."
    static let savedRecoveryKeyQuestion = "Have you saved your recovery key?"
    static let confirmSavedRecoveryKey = "I have saved my recovery key"
    static let showRecoveryKey = "Show recovery key"
    static let recoveryKeyUnavailable = "Could not show recovery key"

    static let finishSignup = "Finish creating your account"
    static let resumeSignup = "Resume signup"
    static let logInInstead = "Log in instead"
    static let discardSignup = "Discard signup"
    static func discardSignupFor(_ email: String) -> String { "Discard saved signup for \(email)?" }
    static let discardSignupDescription =
        "This clears the saved setup on this device. It does not delete the account."
    static let saveAccount = "Save account"
    static let retrySaving = "Retry saving"
    static let retrySavingDescription =
        "We couldn't finish saving your account. Please try again."

    static let savedAccountsDamaged = "Couldn’t open saved accounts on this device."
}
