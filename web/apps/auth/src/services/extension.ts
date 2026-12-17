import {
    savedKeyAttributes,
    savedLocalUser,
} from "ente-accounts/services/accounts-db";
import { isExtension } from "ente-base/app";
import log from "ente-base/log";
import { apiOrigin } from "ente-base/origins";
import { clearSessionStorage } from "ente-base/session-storage";
import { savedAuthToken } from "ente-base/token";
import { z } from "zod";
import {
    AuthenticatorEntityKey,
    decryptAuthenticatorKey,
    getAuthenticatorEntityKey,
} from "./remote";

interface ExtensionStorage {
    get: (key: string | string[]) => Promise<Record<string, unknown>>;
    set: (items: Record<string, unknown>) => Promise<void>;
    remove: (key: string | string[]) => Promise<void>;
}

declare const chrome: {
    action: { openPopup: (options: { windowId: number }) => Promise<void> };
    extension: { getViews: (filter: { tabId?: number }) => Window[] };
    runtime: { getURL: (path: string) => string };
    storage: {
        local: ExtensionStorage & {
            setAccessLevel: (options: {
                accessLevel: "TRUSTED_CONTEXTS";
            }) => Promise<void>;
        };
        session: ExtensionStorage;
    };
    tabs: {
        create: (options: {
            url: string;
            active: boolean;
        }) => Promise<{ id?: number; windowId: number }>;
        get: (id: number) => Promise<{ windowId: number }>;
        update: (id: number, options: { active: true }) => Promise<unknown>;
        getCurrent: () => Promise<{ id?: number } | undefined>;
        remove: (id: number) => Promise<void>;
    };
    windows: {
        get: (id: number) => Promise<{ focused: boolean }>;
        getCurrent: () => Promise<{ id: number; focused: boolean }>;
        update: (id: number, options: { focused: true }) => Promise<unknown>;
        create: (options: {
            tabId: number;
            type: "popup";
            width: number;
            height: number;
        }) => Promise<unknown>;
    };
};

export const isExtensionPopup = (view?: Window) =>
    isExtension &&
    new URLSearchParams((view ?? window).location.search).get("popup") === "1";

export const withSignInLock = <T>(action: () => Promise<T>) =>
    navigator.locks.request("extension-sign-in", action);

export const openExtensionSignIn = () => withSignInLock(focusOrOpenSignIn);

const signInKeys = ["signInTabID", "originWindowID"];

const focusOrOpenSignIn = async () => {
    if (typeof (await extensionSession()) !== "string") {
        window.location.reload();
        return;
    }
    const existing = await signInTab();
    if (existing) {
        await chrome.tabs.update(existing.id, { active: true });
        await chrome.windows.update(existing.windowId, { focused: true });
        window.close();
        return;
    }

    const { id, windowId } = await chrome.tabs.create({
        url: chrome.runtime.getURL("index.html"),
        active: false,
    });
    if (id === undefined) throw new Error("Missing extension sign-in tab");
    try {
        await chrome.storage.session.set({
            signInTabID: id,
            originWindowID: windowId,
        });
        await chrome.windows.create({
            tabId: id,
            type: "popup",
            width: 440,
            height: 720,
        });
        window.close();
    } catch (e) {
        await Promise.allSettled([
            chrome.storage.session.remove(signInKeys),
            chrome.tabs.remove(id),
        ]);
        throw e;
    }
};

const signInTab = async () => {
    const { signInTabID } = await chrome.storage.session.get("signInTabID");
    if (typeof signInTabID !== "number") return;
    const tab = await chrome.tabs.get(signInTabID).catch(() => undefined);
    if (!tab || !chrome.extension.getViews({ tabId: signInTabID }).length)
        return;
    return { id: signInTabID, windowId: tab.windowId };
};

const clearPopupSession = async () => {
    const tab = await signInTab();
    await forgetPopupSession();
    await chrome.storage.session.remove(signInKeys);
    if (tab)
        await chrome.tabs
            .remove(tab.id)
            .catch((e: unknown) =>
                log.warn("Could not close the previous sign-in window", e),
            );
};

export type PopupSession = z.infer<typeof PopupSession>;
type PopupKey = PopupSession["authenticatorKey"];

export const unwrapPopupKey = async (
    masterKey: string,
    wrappedKey: AuthenticatorEntityKey | null,
): Promise<PopupKey> => ({
    key: wrappedKey
        ? await decryptAuthenticatorKey(wrappedKey, masterKey)
        : null,
    wrappedKey,
});

export const unlockExtensionPopup = (authenticatorKey: PopupKey) =>
    withSignInLock(async () => {
        await clearPopupSession();
        await savePopupSession(authenticatorKey);
    });

export const finishExtensionSignIn = async (masterKey: string) => {
    const tabID = (await chrome.tabs.getCurrent())?.id;
    const { signInTabID } = await chrome.storage.session.get("signInTabID");
    if (tabID === undefined || tabID !== signInTabID) {
        clearSessionStorage();
        return false;
    }
    const wrappedKey = (await getAuthenticatorEntityKey()) ?? null;
    const authenticatorKey = await unwrapPopupKey(masterKey, wrappedKey);
    return withSignInLock(async () => {
        const { signInTabID, originWindowID } =
            await chrome.storage.session.get(signInKeys);
        if (signInTabID !== tabID) {
            clearSessionStorage();
            return false;
        }
        await savePopupSession(authenticatorKey);
        clearSessionStorage();
        try {
            await chrome.storage.session.remove(signInKeys);
            if (typeof originWindowID === "number")
                await returnToPopup(originWindowID, tabID);
        } catch (e) {
            log.warn("Could not return to the Auth popup", e);
        }
        return true;
    });
};

export const closeExtensionSignIn = async () => {
    const tab = await chrome.tabs.getCurrent();
    if (tab?.id !== undefined) await chrome.tabs.remove(tab.id);
};

const returnToPopup = async (windowId: number, signInTabID: number) => {
    const signInWindow = await chrome.windows.getCurrent();
    if (!signInWindow.focused) return;
    await chrome.windows.update(windowId, { focused: true });
    try {
        await chrome.action.openPopup({ windowId });
    } catch {
        if ((await chrome.windows.get(windowId)).focused)
            await chrome.windows.update(signInWindow.id, { focused: true });
        return;
    }
    await chrome.tabs.remove(signInTabID);
};

const PopupSession = z.object({
    id: z.string(),
    owner: z.string(),
    syncedAt: z.number().optional(),
    authenticatorKey: z.object({
        key: z.string().nullable(),
        wrappedKey: AuthenticatorEntityKey.nullable(),
    }),
});

export const extensionStorage = () => chrome.storage;

export const accountOwner = async () => {
    const user = savedLocalUser();
    if (
        !user?.token ||
        user.token !== (await savedAuthToken()) ||
        !savedKeyAttributes()
    )
        return;
    return JSON.stringify([await apiOrigin(), user.id]);
};

const savePopupSession = async (authenticatorKey: PopupKey) => {
    const owner = await accountOwner();
    if (!owner || (await isExtensionLogoutPending()))
        throw new Error("Auth account changed");
    await chrome.storage.session.set({
        authSession: { owner, id: crypto.randomUUID(), authenticatorKey },
    });
};

export const extensionSession = async () => {
    const owner = await accountOwner();
    if (!owner) return "login";
    const { authSession } = await chrome.storage.session.get("authSession");
    const session = PopupSession.safeParse(authSession);
    if (!session.success || session.data.owner !== owner) return "unlock";
    return session.data;
};

const forgetPopupSession = async () => {
    await chrome.storage.session.remove(["authSession", "authenticatorKey"]);
    for (const view of chrome.extension.getViews({})) {
        if (view !== window && isExtensionPopup(view)) view.close();
    }
};

export const clearExtensionUnlock = () =>
    withSignInLock(() =>
        isExtensionPopup() ? clearPopupSession() : forgetPopupSession(),
    );

export const expireExtensionSession = async () => {
    await setExtensionLogoutPending(true);
    await clearExtensionUnlock();
};

export const initializeExtensionStorage = () =>
    chrome.storage.local.setAccessLevel({ accessLevel: "TRUSTED_CONTEXTS" });

export const isExtensionLogoutPending = async () =>
    (await chrome.storage.local.get("logoutPending")).logoutPending === true;

export const setExtensionLogoutPending = (pending: boolean) =>
    pending
        ? chrome.storage.local.set({ logoutPending: true })
        : chrome.storage.local.remove("logoutPending");
