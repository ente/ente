import {
    consumeSentSpaceInviteFriend,
    savePendingSpaceInvite,
    savedPendingSpaceInvite,
} from "services/invite";
import { requestFriendByUsername } from "services/space";
import { inviterNotReadyMessage } from "utils/friend-errors";
import { sendPendingSpaceFriendRequest } from "utils/pending-friend-request";
import { beforeEach, expect, test, vi } from "vitest";

vi.mock("services/space", () => ({ requestFriendByUsername: vi.fn() }));

const refusedWith = (name: string) =>
    vi
        .mocked(requestFriendByUsername)
        .mockRejectedValue(Object.assign(new Error(name), { name }));

beforeEach(() => {
    const saved = new Map<string, string>();
    vi.stubGlobal("sessionStorage", {
        getItem: (key: string) => saved.get(key) ?? null,
        setItem: (key: string, value: string) => saved.set(key, value),
        removeItem: (key: string) => saved.delete(key),
    });
    savePendingSpaceInvite({ spaceUsername: "alice" });
});

test("an inviter without a key pair is told to Home once", async () => {
    refusedWith("friend_not_ready");

    expect(await sendPendingSpaceFriendRequest()).toBe(true);

    expect(savedPendingSpaceInvite()).toBeUndefined();
    const friend = consumeSentSpaceInviteFriend();
    expect(friend).toEqual({ fullName: "", username: "alice", notReady: true });
    expect(consumeSentSpaceInviteFriend()).toBeUndefined();
    expect(inviterNotReadyMessage("alice")).toBe(
        "Tell @alice you've joined. Once they open Space, you can add them.",
    );
});

test("a sent request is told to Home as before", async () => {
    vi.mocked(requestFriendByUsername).mockResolvedValue("requested");

    expect(await sendPendingSpaceFriendRequest()).toBe(true);

    const friend = consumeSentSpaceInviteFriend();
    expect(friend).toEqual({ fullName: "", username: "alice" });
});

test("any other failure keeps the invite and tells Home nothing", async () => {
    refusedWith("self_friendship");

    await expect(sendPendingSpaceFriendRequest()).rejects.toThrow();

    expect(savedPendingSpaceInvite()).toEqual({ spaceUsername: "alice" });
    expect(consumeSentSpaceInviteFriend()).toBeUndefined();
});
