import { isNamedError } from "ente-base/error";
import {
    clearPendingSpaceInvite,
    clearPendingSpaceInviteFriend,
    clearPendingSpaceInviteIntent,
    saveSentSpaceInviteFriend,
    savedPendingSpaceInvite,
    savedPendingSpaceInviteFriend,
} from "services/invite";
import { requestFriendByUsername } from "services/space";

export const sendPendingSpaceFriendRequest = async () => {
    const pendingInvite = savedPendingSpaceInvite();
    if (!pendingInvite) return false;

    const pendingFriend = savedPendingSpaceInviteFriend() ?? {
        fullName: "",
        username: pendingInvite.spaceUsername,
    };
    const notReady = (error: unknown) => {
        if (!isNamedError(error, "friend_not_ready")) throw error;
        return "notReady" as const;
    };
    const status = await requestFriendByUsername(pendingInvite).catch(notReady);
    clearPendingSpaceInvite();
    clearPendingSpaceInviteFriend();
    clearPendingSpaceInviteIntent();
    if (status == "requested") saveSentSpaceInviteFriend(pendingFriend);
    if (status == "notReady") {
        saveSentSpaceInviteFriend({ ...pendingFriend, notReady: true });
    }
    return true;
};
