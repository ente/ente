import Foundation
import Intents
import UserNotifications
import os

final class NotificationService: UNNotificationServiceExtension {
    private struct PendingDelivery {
        var contentHandler: ((UNNotificationContent) -> Void)?
        var fallback: UNNotificationContent?
    }

    private let delivery = OSAllocatedUnfairLock(uncheckedState: PendingDelivery())

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let userInfo = request.content.userInfo
        guard let ciphertextB64 = userInfo[SpacePushConstants.ciphertextField] as? String,
            let content = request.content.mutableCopy() as? UNMutableNotificationContent
        else {
            contentHandler(request.content)
            return
        }

        content.title = SpacePushConstants.title
        content.subtitle = ""
        content.body = SpacePushConstants.genericBody

        let fallback = content.copy() as? UNNotificationContent
        delivery.withLockUnchecked { state in
            state.contentHandler = contentHandler
            state.fallback = fallback
        }

        if let store = SpacePushStore.fromBundle(),
            case .found(let key) = store.readKey(),
            let ciphertext = decodePushCiphertext(ciphertextB64),
            let plaintext = try? decryptSpaceNotification(
                ciphertext: ciphertext, privateKey: key.privateKey),
            let event = SpacePushEvent.parse(plaintext)
        {
            let names = store.readNames(loginId: key.loginId)
            let actor = event.displayActor(names: names)
            let fullBody = event.notificationBody(mySpaceId: key.mySpaceId, actorName: actor)
            content.body = fullBody
            content.threadIdentifier = event.threadIdentifier

            if let avatarData = store.readAvatar(
                loginId: key.loginId, actorSpaceId: event.actorSpaceId)
            {
                let shortBody = event.communicationBody(mySpaceId: key.mySpaceId)
                let handle = INPersonHandle(value: event.actorSpaceId, type: .unknown)
                let sender = INPerson(
                    personHandle: handle,
                    nameComponents: nil,
                    displayName: actor,
                    image: INImage(imageData: avatarData),
                    contactIdentifier: nil,
                    customIdentifier: event.actorSpaceId,
                    isMe: false,
                    suggestionType: .none)
                let intent = INSendMessageIntent(
                    recipients: nil,
                    outgoingMessageType: .outgoingMessageText,
                    content: shortBody,
                    speakableGroupName: nil,
                    conversationIdentifier: event.threadIdentifier,
                    serviceName: SpacePushConstants.title,
                    sender: sender,
                    attachments: nil)
                content.body = shortBody
                if let updated = try? content.updating(from: intent) {
                    finish(updated)
                    return
                }
                content.body = fullBody
            }
        }

        finish(content)
    }

    override func serviceExtensionTimeWillExpire() {
        finish(nil)
    }

    private func finish(_ content: UNNotificationContent?) {
        let pending = delivery.withLockUnchecked {
            state -> (
                ((UNNotificationContent) -> Void)?, UNNotificationContent?
            ) in
            let handler = state.contentHandler
            let result = content ?? state.fallback
            state.contentHandler = nil
            state.fallback = nil
            return (handler, result)
        }
        if let handler = pending.0, let result = pending.1 {
            handler(result)
        }
    }
}
